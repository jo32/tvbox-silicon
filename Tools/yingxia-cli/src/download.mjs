// Spider code fetched once per run and shared by source sniffing and the host that finally runs it.
import { fetchBytes } from './fetch.mjs';
import { Failure } from './errors.mjs';

const downloads = new Map();
export async function download(url) {
    const key = url.href;
    if (!downloads.has(key)) downloads.set(key, fetchBytes(url, { timeout: 60000 }).then(r => r.data));
    try { return await downloads.get(key); }
    catch (error) { downloads.delete(key); throw new Failure(`download failed: ${url.href}: ${error.message}`); }
}
