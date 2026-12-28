import ms from "npm:ms@2.1.3";

const kept: Uint8Array[] = [];

Deno.serve(async (request) => {
  const asked = new URL(request.url).searchParams;
  for (let i = 0; i < Number(asked.get("mebibytes")); i++) kept.push(new Uint8Array(1 << 20).fill(1));
  await new Promise((done) => setTimeout(done, ms(`${asked.get("after") ?? 0}ms`)));
  return new Response(`hello ${Deno.env.get("NAME") ?? "stranger"}`);
});
