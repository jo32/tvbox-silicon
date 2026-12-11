// A failed script call: code, diagnostics and the raw envelope travel with the message.
export class Failure extends Error {
    constructor(message, { code, diag, envelope } = {}) { super(message); this.code = code; this.diag = diag ?? []; this.envelope = envelope; }
}
