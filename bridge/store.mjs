import { DatabaseSync } from 'node:sqlite';

export function openStore(location) {
    const db = new DatabaseSync(location);
    db.exec('PRAGMA journal_mode = WAL');
    db.exec('PRAGMA busy_timeout = 5000');
    db.exec(
        'CREATE TABLE IF NOT EXISTS messages (' +
        'account TEXT, chat TEXT, id TEXT, text TEXT, sender TEXT, mine INTEGER, ' +
        'sentAt REAL, recalled INTEGER DEFAULT 0, unread INTEGER DEFAULT 0, PRIMARY KEY (account, chat, id));' +
        'CREATE INDEX IF NOT EXISTS message_chat_time ON messages (account, chat, sentAt DESC);' +
        'CREATE TABLE IF NOT EXISTS submissions (' +
        'account TEXT, requestID TEXT, chat TEXT, messageID TEXT, PRIMARY KEY (account, requestID));'
    );
    return db;
}

export function saveMessage(db, account, chat, message, unread = false) {
    db.prepare(
        'INSERT INTO messages (account, chat, id, text, sender, mine, sentAt, unread) ' +
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING'
    ).run(account, chat, message.id, message.text, message.sender, +message.mine, message.sentAt, +unread);
}

export function displayMessage(row) {
    return {
        id: row.id, text: row.recalled ? '' : row.text, sender: row.sender,
        mine: Boolean(row.mine), recalled: Boolean(row.recalled), sentAt: row.sentAt,
    };
}

export function peerID(value) {
    const id = String(value ?? '');
    return /^[1-9]\d{0,15}$/.test(id) && Number.isSafeInteger(Number(id)) ? id : null;
}

export function messageID(value) {
    const id = String(value ?? '');
    return /^-?[1-9]\d{0,15}$/.test(id) && Number.isSafeInteger(Number(id)) ? id : null;
}

const previews = new Map([
    ['image', '[图片]'], ['record', '[语音]'], ['video', '[视频]'],
    ['file', '[文件]'], ['face', '[表情]'], ['sticker', '[贴纸]'],
    ['json', '[卡片]'], ['xml', '[卡片]'], ['forward', '[聊天记录]'],
    ['reply', '[回复] '], ['markdown', '[富文本]'],
]);

export function messageText(value, fallback) {
    if (typeof value === 'string') return value.slice(0, 6000) || '[消息]';
    if (!Array.isArray(value)) return String(fallback || '[消息]').slice(0, 6000);
    return value.slice(0, 100).map(segment => {
        if (segment?.type === 'text') return String(segment.data?.text ?? '');
        if (segment?.type === 'at') return '@' + (segment.data?.qq === 'all' ? '全体成员' : (segment.data?.qq ?? '成员')) + ' ';
        return previews.get(segment?.type) ?? '[消息]';
    }).join('').slice(0, 6000) || '[消息]';
}

export function recordEvent(db, event) {
    const account = peerID(event.self_id);
    const id = messageID(event.message_id);
    if (!account || !id) return;
    if (event.post_type === 'notice' && ['friend_recall', 'group_recall'].includes(event.notice_type)) {
        const group = peerID(event.group_id);
        if (group) {
            db.prepare('UPDATE messages SET recalled = 1 WHERE account = ? AND chat = ? AND id = ?')
                .run(account, 'group-' + group, id);
        } else {
            db.prepare("UPDATE messages SET recalled = 1 WHERE account = ? AND chat LIKE 'direct-%' AND id = ?")
                .run(account, id);
        }
        return;
    }
    if (!['message', 'message_sent'].includes(event.post_type)) return;
    const group = event.message_type === 'group';
    if (!group && event.message_type !== 'private') return;
    const mine = event.post_type === 'message_sent' || peerID(event.sender?.user_id) === account;
    const peer = peerID(group ? event.group_id : (mine ? event.target_id ?? event._peerUid ?? event.user_id : event.user_id));
    if (!peer || (!group && peer === account)) return;
    const chat = (group ? 'group-' : 'direct-') + peer;
    const sender = mine ? '我' : String(event.sender?.card || event.sender?.nickname || event.sender?.user_id || '成员').slice(0, 160);
    saveMessage(db, account, chat, {
        id, sender, mine,
        text: messageText(event.message, event.raw_message),
        sentAt: Number(event.time) > 0 ? Number(event.time) : Date.now() / 1000,
    }, !mine);
}
