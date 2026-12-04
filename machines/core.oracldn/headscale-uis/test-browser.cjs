const { createHash, X509Certificate } = require("node:crypto");
const { readFileSync } = require("node:fs");
const { connect } = require("node:net");
const { createServer } = require("node:tls");
const { chromium } = require(process.env.PLAYWRIGHT_DRIVER);

const runtime = process.argv[2];
const cert = readFileSync(`${runtime}/test.crt`);
const certificatePin = createHash("sha256")
  .update(
    new X509Certificate(cert).publicKey.export({ type: "spki", format: "der" }),
  )
  .digest("base64");
const views = {
  "headscale-ui": "/web/users.html",
  "headscale-admin": "/admin/users",
  "headscale-piying": "/dashboard/user",
  "headscale-munmun": "/members",
  headplane: "/admin/users",
  headcontrol: "/users",
  "headscale-panel": "/panel/network-identities",
  "headscale-web": "/users",
  "headscale-webui": "/#/user",
  "headscale-yoofi": "/admin/users",
  panescale: "/users",
};

// Model the VIP TLS boundary while preserving browser origins and Secure cookies.
const tls = createServer(
  {
    cert,
    key: readFileSync(`${runtime}/test.key`),
  },
  (client) => {
    const name = client.servername?.replace(/\.dalby\.ts\.net$/, "");
    if (!Object.hasOwn(views, name)) return client.destroy();
    const upstream = connect(`${runtime}/ingress/${name}.sock`);
    upstream.on("error", () => client.destroy());
    client.on("error", () => upstream.destroy());
    client.on("close", () => upstream.destroy());
    upstream.on("close", () => client.destroy());
    client.pipe(upstream).pipe(client);
  },
);

async function run() {
  await new Promise((resolve) => tls.listen(41211, "127.0.0.1", resolve));
  const browser = await chromium.launch({
    args: [
      "--disable-dev-shm-usage",
      `--ignore-certificate-errors-spki-list=${certificatePin}`,
      "--host-resolver-rules=MAP *.dalby.ts.net 127.0.0.1:41211",
      "--renderer-process-limit=2",
    ],
  });
  const failures = [];
  try {
    for (const [name, path] of Object.entries(views)) {
      const context = await browser.newContext();
      context.setDefaultTimeout(10_000);
      await context.route("**/*", (route) => {
        const host = new URL(route.request().url()).hostname;
        return host.endsWith(".dalby.ts.net")
          ? route.continue()
          : route.abort();
      });
      const page = await context.newPage();
      const http = [];
      page.on("response", (response) => {
        const path = new URL(response.url()).pathname;
        if (path.includes("/api/") || response.status() >= 400) {
          http.push(`${response.status()} ${path}`);
        }
      });
      try {
        page.on("pageerror", (error) =>
          console.error(`${name}: ${error.message}`),
        );
        const origin = `https://${name}.dalby.ts.net`;
        if (name === "headscale-panel") {
          await page.goto(`${origin}/panel/`);
          await page.waitForFunction(
            () =>
              JSON.parse(localStorage.getItem("auth-storage") ?? "{}").state
                ?.isAuthenticated,
          );
        }
        if (name === "headscale-munmun") {
          await page.goto(`${origin}/`);
          await page.waitForURL("**/home");
        }
        await page.goto(`${origin}${path}`);
        await page
          .getByText("shared-ui-state")
          .first()
          .waitFor({ timeout: 15_000 });
        if (name === "headcontrol") {
          await page.getByRole("button", { name: "Add User" }).click();
          const modal = page.locator("#create-user-modal");
          await modal
            .locator('input[name="name"]')
            .fill("browser-created-user");
          await modal.getByRole("button", { name: "Create User" }).click();
          await page.getByText("browser-created-user").first().waitFor();
        }
        if (name === "headscale-panel") {
          await page.getByText("browser-created-user").first().waitFor();
        }
        if (name === "headscale-webui") {
          await page
            .getByRole("button", { name: "Create User" })
            .locator("svg")
            .waitFor();
          await page.goto(`${origin}/#/policy`);
          await page
            .locator(".monaco-editor .view-lines")
            .getByText(/acls/)
            .first()
            .waitFor();
        }
        if (name === "panescale") {
          const add = page.getByRole("button", { name: "Add user" });
          await add.locator("svg").waitFor();
          await add.click();
          const dialog = page.getByRole("dialog", { name: "Add user" });
          await dialog
            .getByLabel("Name", { exact: true })
            .fill("panescale-created-user");
          await dialog.getByRole("button", { name: "Add user" }).click();
          await page.getByText("panescale-created-user", { exact: true }).waitFor();
        }
        console.log(
          `${name}: fresh browser displays the shared Headscale user`,
        );
      } catch (error) {
        console.error(name, error.message, page.url(), http.join(", "));
        console.error(
          (
            await page
              .locator("body")
              .innerText({ timeout: 1000 })
              .catch(() => "")
          ).slice(0, 900),
        );
        failures.push(new Error(name, { cause: error }));
      } finally {
        await context.close();
      }
    }
  } finally {
    await browser.close();
  }
  if (failures.length)
    throw new AggregateError(failures, "Console browser checks failed");
}
run()
  .catch((error) => {
    console.error(error);
    process.exitCode = 1;
  })
  .finally(() => tls.close());
