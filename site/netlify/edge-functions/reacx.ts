import type { Config, Context } from "@netlify/edge-functions";

export default async (request: Request, _context: Context) => {
  const ua = request.headers.get("user-agent") || "";
  if (/PowerShell|WindowsPowerShell|curl|Wget/i.test(ua)) {
    return new URL("/reacx.ps1", request.url);
  }
  return;
};

export const config: Config = { path: "/" };
