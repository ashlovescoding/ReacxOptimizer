export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const ua = request.headers.get("user-agent") || "";
    const isCliClient = /PowerShell|WindowsPowerShell|curl|Wget|Invoke-RestMethod/i.test(ua);
    const wantsScript =
      url.pathname === "/win" ||
      url.pathname === "/ps" ||
      url.searchParams.get("raw") === "1" ||
      (url.pathname === "/" && isCliClient);

    console.log(JSON.stringify({
      message: "reacx request",
      path: url.pathname,
      servedScript: wantsScript
    }));

    if (wantsScript) {
      const scriptUrl = new URL("/reacx.ps1", url.origin);
      const assetRes = await env.ASSETS.fetch(new Request(scriptUrl, { method: "GET" }));
      const headers = new Headers(assetRes.headers);
      headers.set("Content-Type", "text/plain; charset=utf-8");
      headers.set("Cache-Control", "public, max-age=300");
      return new Response(assetRes.body, { status: assetRes.status, headers });
    }

    return env.ASSETS.fetch(request);
  }
};
