// Asks yingxia-guard (private repo jo32/yingxia-guard, a service binding) whether to answer a request. Returns a response
// to send instead, or undefined to go on. Without the guard, or when it fails or is slow, every request goes on.

export interface GuardOptions {
  worker: string;    // which Worker asks
  route?: string;    // a short route group, e.g. "me"; none for pictures and web pages
  appOnly?: boolean; // only the app calls it
  pass?: string;     // App Attest outcome, from the Worker that checks passes
  device?: string;   // the attested key the pass was made for
}
interface Refusal { status: number; headers: Record<string, string>; body: string | null }
export interface GuardEnv { GUARD?: unknown }
interface Guard { check(visit: object): Promise<Refusal | null> }

const PATIENCE = 500; // ms

export async function guard(request: Request, env: GuardEnv, options: GuardOptions): Promise<Response | undefined> {
  if (!env.GUARD) return undefined;
  const { headers } = request;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    const refusal = await Promise.race([
      (env.GUARD as Guard).check({ ...options, method: request.method, path: new URL(request.url).pathname, agent: headers.get("user-agent"),
        ip: headers.get("cf-connecting-ip") ?? "", signature: headers.get("x-yingxia-sig"), client: headers.get("x-yingxia-client"), token: headers.get("x-yingxia-pass") }),
      new Promise<null>((resolve) => { timer = setTimeout(() => resolve(null), PATIENCE); }),
    ]);
    return refusal ? new Response(refusal.body, { status: refusal.status, headers: refusal.headers }) : undefined;
  } catch {
    return undefined;
  } finally {
    clearTimeout(timer);
  }
}
