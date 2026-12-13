import { timingSafeEqual } from 'node:crypto';
import { mkdirSync } from 'node:fs';
import { createServer } from 'node:http';
import { dirname, resolve } from 'node:path';
import { BridgeError, OneBot } from './onebot.mjs';
import { displayMessage, messageID, openStore, peerID, recordEvent, saveMessage } from './store.mjs';

const token = process.env.WRISTQQ_TOKEN ?? '';
if (!/^[!-~]{24,}$/.test(token)) throw new Error('请设置 WRISTQQ_TOKEN。');
const authorization = Buffer.from('Bearer ' + token);
const webAddress = process.env.QQ_LOGIN_WEB_URL ? new URL(process.env.QQ_LOGIN_WEB_URL) : null;
if (webAddress && !['http:', 'https:'].includes(webAddress.protocol)) {
    throw new Error('QQ_LOGIN_WEB_URL 需要 HTTP 或 HTTPS 地址。');
}
const location = resolve(process.env.WRISTQQ_DB || 'data/wristqq.sqlite');
mkdirSync(dirname(location), { recursive: true, mode: 0o700 });
process.umask(0o077);
const db = openStore(location);
const bot = new OneBot(process.env.ONEBOT_WS_URL || 'ws://127.0.0.1:3001',
    process.env.ONEBOT_TOKEN, event => recordEvent(db, event));

let contactCache;
let contactRequest;

function json(response, value, status = 200) {
    response.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
    response.end(JSON.stringify(value));
}

function empty(response) {
    response.writeHead(204);
    response.end();
}

async function body(request) {
    const chunks = [];
    let size = 0;
    for await (const chunk of request) {
        size += chunk.length;
        if (size > 14000) throw new BridgeError(413, '请求太大。');
        chunks.push(chunk);
    }
    let parsed;
    try { parsed = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
    catch { throw new BridgeError(400, '请求内容有误。'); }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new BridgeError(400, '请求内容有误。');
    return parsed;
}

async function loginWeb(path) {
    if (!webAddress) throw new BridgeError(404, '没有配置扫码服务。');
    try {
        return await fetch(new URL(path, webAddress), { redirect: 'error', signal: AbortSignal.timeout(5000) });
    } catch {
        throw new BridgeError(502, '无法连接 QQ 扫码服务。');
    }
}

async function currentStatus() {
    let canShowQR = false;
    let canRefreshQR = false;
    if (webAddress) {
        const response = await loginWeb('/api/status');
        if (!response.ok) throw new BridgeError(502, '无法读取 QQ 扫码状态。');
        const upstream = await response.json();
        canShowQR = !upstream.logged_in && upstream.qrcode_available === true;
        canRefreshQR = !upstream.logged_in && upstream.qrcode_refreshable === true;
        if (!upstream.session_ready) return { ready: false, canShowQR, canRefreshQR };
    }
    if (!bot.connected) return { ready: false, canShowQR, canRefreshQR };
    const account = await bot.call('get_login_info');
    const accountID = peerID(account?.user_id);
    return { ready: Boolean(accountID), accountID, displayName: String(account?.nickname || ''),
        canShowQR: false, canRefreshQR: false };
}

async function accountForRequest() {
    const status = await currentStatus();
    if (!status.ready) throw new BridgeError(503, '请先在 QQ 中确认扫码登录，并等待消息桥上线。');
    return status.accountID;
}

function contact(kind, peer, name) {
    return { id: kind + '-' + peer, kind, name: String(name || peer).slice(0, 160),
        detail: peer, lastAt: null, unread: 0 };
}

async function contacts(account) {
    if (contactCache?.account === account && contactCache.expires > Date.now()) return contactCache.data;
    if (contactRequest?.account === account) return contactRequest.promise;
    const promise = (async () => {
        const [direct, group] = await Promise.all([bot.call('get_friend_list'), bot.call('get_group_list')]);
        const friends = (direct ?? []).flatMap(item => {
            const peer = peerID(item.user_id);
            return peer ? [contact('direct', peer, item.remark || item.nickname)] : [];
        });
        const groups = (group ?? []).flatMap(item => {
            const peer = peerID(item.group_id);
            return peer ? [contact('group', peer, item.group_name)] : [];
        });
        const sortByName = (a, b) => a.name.localeCompare(b.name, 'zh-CN');
        const data = { friends: friends.sort(sortByName), groups: groups.sort(sortByName) };
        contactCache = { account, expires: Date.now() + 60_000, data };
        return data;
    })();
    contactRequest = { account, promise };
    try { return await promise; }
    finally { if (contactRequest?.promise === promise) contactRequest = undefined; }
}

async function inbox(account) {
    const book = await contacts(account);
    const directory = new Map([...book.friends, ...book.groups].map(item => [item.id, item]));
    const rows = db.prepare(
        'SELECT chat, sentAt, text, recalled, sender, totalUnread FROM (' +
        'SELECT *, ROW_NUMBER() OVER (PARTITION BY chat ORDER BY sentAt DESC, rowid DESC) AS position, ' +
        'SUM(unread) OVER (PARTITION BY chat) AS totalUnread FROM messages WHERE account = ?) ' +
        'WHERE position = 1 ORDER BY sentAt DESC LIMIT 250'
    ).all(account);
    return rows.map(row => {
        const [kind, peer] = row.chat.split('-');
        const item = directory.get(row.chat) ?? contact(kind, peer, kind === 'direct' && row.sender !== '我' ? row.sender : '');
        return { ...item, lastAt: row.sentAt, unread: row.totalUnread, detail: row.recalled
            ? '消息已撤回' : (kind === 'group' ? row.sender + '：' : '') + row.text };
    });
}

function findMessage(account, chat, id) {
    return db.prepare('SELECT * FROM messages WHERE account = ? AND chat = ? AND id = ?').get(account, chat, id);
}

async function sendMessage(account, chat, kind, peer, payload) {
    const text = typeof payload.text === 'string' ? payload.text.trim() : '';
    if (!text || text.length > 3000 || typeof payload.requestID !== 'string' ||
        !/^[a-f0-9-]{36}$/i.test(payload.requestID)) {
        throw new BridgeError(400, '请输入不超过 3000 字符的消息。');
    }
    const requestID = payload.requestID.toLowerCase();
    const existing = db.prepare('SELECT chat, messageID FROM submissions WHERE account = ? AND requestID = ?')
        .get(account, requestID);
    if (existing) {
        const saved = existing.chat === chat && existing.messageID && findMessage(account, chat, existing.messageID);
        if (saved) return displayMessage(saved);
        throw new BridgeError(409, '这条消息正在发送或结果待确认。请刷新会话查看。');
    }

    const segments = [{ type: 'text', data: { text } }];
    if (payload.reply != null) {
        const original = messageID(payload.reply) && findMessage(account, chat, payload.reply);
        if (!original || original.recalled) throw new BridgeError(400, '这条消息已无法回复。');
        segments.unshift({ type: 'reply', data: { id: original.id } });
    }

    db.prepare('INSERT INTO submissions (account, requestID, chat) VALUES (?, ?, ?)').run(account, requestID, chat);
    const group = kind === 'group';
    let result;
    try {
        result = await bot.call(group ? 'send_group_msg' : 'send_private_msg', {
            [group ? 'group_id' : 'user_id']: Number(peer), message: segments,
        });
    } catch (error) {
        if (error instanceof BridgeError && !error.uncertain) {
            db.prepare('DELETE FROM submissions WHERE account = ? AND requestID = ?').run(account, requestID);
        }
        throw error;
    }
    const id = messageID(result?.message_id);
    if (!id) throw new BridgeError(502, 'QQ 未确认送达。请刷新会话查看。');
    db.exec('BEGIN');
    try {
        saveMessage(db, account, chat, {
            id, text: (payload.reply != null ? '[回复] ' : '') + text, sender: '我',
            mine: true, sentAt: Date.now() / 1000,
        });
        db.prepare('UPDATE submissions SET messageID = ? WHERE account = ? AND requestID = ?')
            .run(id, account, requestID);
        db.exec('COMMIT');
    } catch (error) {
        db.exec('ROLLBACK');
        throw error;
    }
    return displayMessage(findMessage(account, chat, id));
}

async function route(request, response) {
    const path = new URL(request.url, 'http://localhost').pathname;
    const method = request.method;
    if (path === '/v1/status' && method === 'GET') return json(response, await currentStatus());
    if (path === '/v1/login/qr' && method === 'GET') {
        const upstream = await loginWeb('/qrcode.png');
        if (!upstream.ok) throw new BridgeError(404, '二维码已失效，请换一个码。');
        const data = Buffer.from(await upstream.arrayBuffer());
        const png = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
        if (data.length > 512_000 || !data.subarray(0, 8).equals(png)) {
            throw new BridgeError(502, '未收到有效的 QQ 登录二维码。');
        }
        response.writeHead(200, { 'Content-Type': 'image/png' });
        return response.end(data);
    }
    if (path === '/v1/login/refresh' && method === 'POST') {
        const upstream = await loginWeb('/api/refresh-qr');
        if (!upstream.ok || (await upstream.json()).ok !== true) {
            throw new BridgeError(503, '暂时无法刷新二维码，请稍后再试。');
        }
        return empty(response);
    }
    if (path === '/v1/conversations' && method === 'GET') {
        return json(response, await inbox(await accountForRequest()));
    }
    if (path === '/v1/contacts' && method === 'GET') {
        return json(response, await contacts(await accountForRequest()));
    }
    const match = /^\/v1\/conversations\/((direct|group)-([1-9]\d*))\/(messages|read)(?:\/(-?[1-9]\d*)\/recall)?$/.exec(path);
    if (!match) throw new BridgeError(404, '没有这个页面。');
    const [, chat, kind, peer, action, id] = match;
    if (!peerID(peer) || (id && (!messageID(id) || action !== 'messages'))) {
        throw new BridgeError(404, '没有这个会话或消息。');
    }
    const account = await accountForRequest();
    if (action === 'messages' && !id && method === 'GET') {
        const rows = db.prepare(
            'SELECT * FROM messages WHERE account = ? AND chat = ? ORDER BY sentAt DESC, rowid DESC LIMIT 100'
        ).all(account, chat);
        return json(response, rows.reverse().map(displayMessage));
    }
    if (action === 'messages' && !id && method === 'POST') {
        return json(response, await sendMessage(account, chat, kind, peer, await body(request)));
    }
    if (action === 'read' && method === 'POST') {
        const payload = await body(request);
        if (!messageID(payload.through)) throw new BridgeError(400, '缺少已读消息。');
        const latest = db.prepare('SELECT sentAt, rowid FROM messages WHERE account = ? AND chat = ? AND id = ?')
            .get(account, chat, payload.through);
        if (latest) {
            db.prepare('UPDATE messages SET unread = 0 WHERE account = ? AND chat = ? ' +
                'AND (sentAt < ? OR (sentAt = ? AND rowid <= ?))')
                .run(account, chat, latest.sentAt, latest.sentAt, latest.rowid);
        }
        return empty(response);
    }
    if (action === 'messages' && id && method === 'POST') {
        const message = findMessage(account, chat, id);
        if (!message?.mine) throw new BridgeError(403, '只能撤回自己发送的消息。');
        if (message.recalled) return json(response, { confirmed: true });
        await bot.call('delete_msg', { message_id: Number(id) });
        return json(response, { confirmed: Boolean(findMessage(account, chat, id)?.recalled) });
    }
    throw new BridgeError(405, '请求方法有误。');
}

const host = process.env.WRISTQQ_HOST || '127.0.0.1';
const port = Number(process.env.WRISTQQ_PORT || 8765);
const server = createServer(async (request, response) => {
    response.setHeader('Cache-Control', 'no-store');
    response.setHeader('X-Content-Type-Options', 'nosniff');
    const received = Buffer.from(request.headers.authorization || '');
    if (received.length !== authorization.length || !timingSafeEqual(received, authorization)) {
        return json(response, { message: '网关令牌无效。' }, 401);
    }
    try { await route(request, response); }
    catch (error) {
        if (response.headersSent) return response.end();
        if (error instanceof BridgeError) return json(response, { message: error.message }, error.status);
        console.error('处理网关请求失败。');
        return json(response, { message: '消息网关暂时无法处理请求。' }, 502);
    }
});
server.listen(port, host, () => console.info('WristQQ 网关正在监听 ' + host + ':' + server.address().port));
