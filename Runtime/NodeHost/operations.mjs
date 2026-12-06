// The app's HTTP task can end before the worker's handler. Keep its operation alive until main.mjs has drained
// every dispatched handler. Control queries are immediate, so cancellation never queues behind long-poll waiters.
export class Operations {
    constructor({ maximum = 256, retained = 4096, retainedMs = 600_000 } = {}) {
        this.maximum = maximum;
        this.retained = retained;
        this.retainedMs = retainedMs;
        this.active = new Map();
        this.completed = new Map();
    }
    validate(id) {
        if (typeof id !== 'string' || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id)) {
            throw new Error('Invalid source operation ID');
        }
    }
    prune() {
        const before = Date.now() - this.retainedMs;
        for (const [id, at] of this.completed) {
            if (at >= before) break;
            this.completed.delete(id);
        }
    }
    begin(id) {
        if (id !== undefined) {
            this.validate(id);
            this.prune();
            if (this.active.has(id) || this.completed.has(id)) throw new Error('The source operation already exists or was cancelled');
            if (this.active.size >= this.maximum) throw new Error('Too many source operations are still running');
            if (this.active.size + this.completed.size >= this.retained) throw new Error('Too many retained source operation IDs');
        }
        const operation = { controller: new AbortController(), handlers: new Set() };
        if (id !== undefined) this.active.set(id, operation);
        return operation;
    }
    finish(id, operation) {
        if (id === undefined || this.active.get(id) !== operation) return;
        this.active.delete(id);
        this.completed.set(id, Date.now());
        this.prune();
    }
    status(id, cancel = false) {
        this.validate(id);
        this.prune();
        const operation = this.active.get(id);
        if (operation) {
            if (cancel) operation.controller.abort();
            return { known: true, completed: false };
        }
        if (this.completed.has(id)) return { known: true, completed: true };
        if (!cancel) return { known: false, completed: false };
        // Cancellation can overtake the original POST. A retained tombstone rejects that late POST before it starts
        // a worker. Plain status queries never manufacture a completion acknowledgement for an unknown operation.
        // Never evict an unexpired cancellation fence to admit another ID. Backpressure is safer than allowing a
        // late original POST to start after cancellation was acknowledged.
        if (this.active.size + this.completed.size >= this.retained) throw new Error('Too many retained source operation IDs');
        this.completed.set(id, Date.now());
        this.prune();
        return { known: true, completed: true };
    }
}
