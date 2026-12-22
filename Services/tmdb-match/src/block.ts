// Clients banned outright, by User-Agent. BLOCKED_AGENTS is a Worker secret (wrangler secret put), not in this repo:
// comma-separated, case-insensitive; an entry matches the start of the User-Agent, or anywhere when it begins with "*".
// Checked before anything else, pictures included. A banned request gets a bare 404, the same as an unknown path:
// nothing says why.

export interface BlockEnv {
  BLOCKED_AGENTS?: string;
}

export function blockedAgent(userAgent: string | null, list: string | undefined): boolean {
  const agent = (userAgent ?? "").trim().toLowerCase();
  if (!agent) return false;
  return (list ?? "").split(",").some((raw) => {
    const entry = raw.trim().toLowerCase();
    if (entry.startsWith("*")) return entry.length > 1 && agent.includes(entry.slice(1));
    return entry !== "" && agent.startsWith(entry);
  });
}

// A response to send instead, or undefined to go on.
export function blockClient(request: Request, env: BlockEnv): Response | undefined {
  return blockedAgent(request.headers.get("user-agent"), env.BLOCKED_AGENTS) ? new Response(null, { status: 404 }) : undefined;
}
