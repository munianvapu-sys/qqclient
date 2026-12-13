import { randomUUID } from 'node:crypto';

export class BridgeError extends Error {
    constructor(status, message, uncertain = false) {
        super(message);
        this.status = status;
        this.uncertain = uncertain;
    }
}

export class OneBot {
    #socket;
    #pending = new Map();

    constructor(address, token, onEvent) {
        this.address = new URL(address);
        if (!['ws:', 'wss:'].includes(this.address.protocol)) throw new Error('请配置 OneBot WebSocket 地址。');
        this.token = token;
        this.onEvent = onEvent;
        this.connect();
    }

    get connected() { return this.#socket?.readyState === WebSocket.OPEN; }

    connect() {
        const socket = new WebSocket(this.address, {
            headers: this.token ? { Authorization: 'Bearer ' + this.token } : {},
        });
        this.#socket = socket;
        const opening = setTimeout(() => socket.close(), 5000);
        socket.addEventListener('open', () => clearTimeout(opening));
        socket.addEventListener('message', ({ data }) => {
            if (typeof data !== 'string') return;
            let packet;
            try { packet = JSON.parse(data); } catch { return; }
            if (!packet || typeof packet !== 'object') return;
            const waiting = this.#pending.get(packet.echo);
            if (waiting) {
                if (packet.status === 'ok' && packet.retcode === 0) waiting.resolve(packet.data);
                else waiting.reject(new BridgeError(502, 'QQ 消息桥拒绝了这次操作。'));
            } else if (packet.post_type) {
                try { this.onEvent(packet); } catch { console.error('无法保存收到的 QQ 事件。'); }
            }
        });
        socket.addEventListener('close', () => {
            clearTimeout(opening);
            for (const waiting of this.#pending.values()) {
                waiting.reject(new BridgeError(503, '消息桥连接中断，操作结果待确认。', true));
            }
            setTimeout(() => this.connect(), 2000);
        });
    }

    async call(action, params = {}) {
        if (!this.connected) throw new BridgeError(503, 'OneBot 消息桥暂时离线。');
        const echo = randomUUID();
        let timeout;
        try {
            return await new Promise((resolve, reject) => {
                timeout = setTimeout(() => {
                    reject(new BridgeError(504, 'QQ 响应超时，操作结果待确认。', true));
                }, 10000);
                this.#pending.set(echo, { resolve, reject });
                this.#socket.send(JSON.stringify({ action, params, echo }));
            });
        } finally {
            clearTimeout(timeout);
            this.#pending.delete(echo);
        }
    }
}
