// Clients banned outright, by User-Agent (README "Banned clients"). BLOCKED_AGENTS: comma-separated, case-insensitive
// prefixes of the User-Agent header, e.g. "CarAuto/" (12-21: one Tencent Cloud server relaying ~10k requests a day
// under "CarAuto/1.0 (iOS)"). Checked before anything else, pictures included; refused with 403 code 40301.

export interface BlockEnv {
  BLOCKED_AGENTS?: string;
}

export function blockedAgent(userAgent: string | null, list: string | undefined): string | undefined {
  const agent = (userAgent ?? "").trim().toLowerCase();
  if (!agent) return undefined;
  return (list ?? "").split(",").map((entry) => entry.trim()).find((prefix) => prefix && agent.startsWith(prefix.toLowerCase()));
}

// A response to send instead, or undefined to go on.
export function blockClient(request: Request, env: BlockEnv): Response | undefined {
  if (!blockedAgent(request.headers.get("user-agent"), env.BLOCKED_AGENTS)) return undefined;
  return Response.json(
    { error: "blocked", code: 40301, reason: "banned-client", message: "This client may not use Yingxia's service. 此客户端不得使用映匣的服务。" },
    { status: 403, headers: { "cache-control": "no-store", "x-yingxia-limit": "40301 banned-client" } },
  );
}
