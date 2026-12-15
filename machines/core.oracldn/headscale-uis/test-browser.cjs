const { createHash, randomBytes, X509Certificate } = require("node:crypto");
const { readFileSync } = require("node:fs");
const { connect } = require("node:net");
const { createServer } = require("node:tls");
const { setTimeout } = require("node:timers/promises");
const { chromium } = require(process.env.PLAYWRIGHT_DRIVER);

const runtime = process.argv[2];
const cert = readFileSync(`${runtime}/test.crt`);
const apiKey = readFileSync(`${runtime}/api-key`, "utf8").trim();
const password = `${randomBytes(16).toString("hex")}Aa#`;
const credentials = "/var/lib/headscale-ui-credentials";
const serverKey = readFileSync(`${credentials}/headscale-api-key`, "utf8");
const passwordFor = (name) =>
  readFileSync(`${credentials}/${name}-password`, "utf8");
const serverSecrets = [
  serverKey,
  passwordFor("headscale-panel"),
  passwordFor("headscale-yoofi"),
];
const serverOnly = process.argv[3] === "server";
const serverApps = new Set([
  "headplane",
  "headcontrol",
  "headscale-panel",
  "headscale-yoofi",
  "panescale",
]);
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
  "headscale-web": "/",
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
    const upstream = connect(`/run/headscale-uis/ingress/${name}.sock`);
    upstream.on("error", () => client.destroy());
    client.on("error", () => upstream.destroy());
    client.on("close", () => upstream.destroy());
    upstream.on("close", () => client.destroy());
    client.pipe(upstream).pipe(client);
  },
);

async function setup(name, page, origin) {
  const button = (name) => page.getByRole("button", { name, exact: true });
  switch (name) {
    case "headscale-ui":
      await page.goto(`${origin}/web/settings.html`);
      await page.locator('input[type="url"]').fill(origin);
      await page.locator('input[type="password"]').fill(apiKey);
      await button("Save API Key").click();
      await button("Edit API Key").waitFor();
      break;
    case "headscale-admin":
      await page.goto(`${origin}/admin/settings`);
      await page.getByLabel("API URL").fill(origin);
      await page.getByLabel("API Key", { exact: true }).fill(apiKey);
      await button("Save Settings").click();
      await page.getByText("Authorized", { exact: true }).waitFor();
      break;
    case "headscale-piying":
      await page.goto(`${origin}/dashboard/login`);
      await page.locator('input[type="password"]').fill(apiKey);
      await page.locator('input[type="submit"]').click();
      await page.waitForURL("**/dashboard/user");
      break;
    case "headscale-munmun":
      await page.goto(origin);
      await page.getByTestId("profile-option-new").click();
      await page.getByTestId("connect-profile-name").fill("Disposable VM");
      await page.getByTestId("connect-server-url").fill(origin);
      await page.getByTestId("connect-api-key").fill(apiKey);
      await page.getByTestId("connect-password").fill(password);
      await page.getByTestId("connect-password-confirm").fill(password);
      await page.getByTestId("connect-save-unlock").click();
      await page.waitForURL("**/home");
      await page.getByTestId("overview-stat-users").click();
      await page.waitForURL("**/members");
      break;
    case "headscale-panel":
      await page.goto(`${origin}/panel/`);
      await page.locator('input[autocomplete="username"]').fill("admin");
      await page
        .locator('input[autocomplete="current-password"]')
        .fill(passwordFor(name));
      await page.locator('button[type="submit"]').click();
      await page.waitForURL((url) => !url.pathname.endsWith("/login"));
      break;
    case "headscale-web":
      await page.goto(origin);
      await page.getByLabel("Headscale URL").fill(origin);
      await page.getByPlaceholder("Enter your API key").fill(apiKey);
      await button("Connect").click();
      break;
    case "headscale-webui":
      await page.goto(origin);
      await page.getByPlaceholder(/Server Url/).fill(origin);
      await page.getByPlaceholder(/Base Domain/).fill("fap");
      await page.getByPlaceholder(/ApiKey/).fill(apiKey);
      await button(/^(Sing in|登录)$/).click();
      await page.waitForURL((url) => !url.hash.includes("login"));
      break;
    case "headscale-yoofi":
      await page.goto(origin);
      await page.getByPlaceholder("Enter your username").fill("admin");
      await page
        .getByPlaceholder("Enter your password")
        .fill(passwordFor(name));
      await button("Log in").click();
      await page.waitForURL(/\/admin\/?$/);
      break;
  }
}

const redact = (value) =>
  [apiKey, password, ...serverSecrets].reduce(
    (text, secret) => text.replaceAll(secret, "[redacted]"),
    String(value),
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
      if (serverOnly && !serverApps.has(name)) continue;
      const context = await browser.newContext({ locale: "en-US" });
      context.setDefaultTimeout(10_000);
      await context.route("**/*", (route) => {
        const url = new URL(route.request().url());
        // The build sandbox is offline. Serve HeadControl's pinned upstream script verbatim.
        if (url.href === "https://unpkg.com/htmx.org@1.9.12") {
          return route.fulfill({
            path: process.env.HEADCONTROL_HTMX,
            contentType: "application/javascript",
          });
        }
        return url.hostname === `${name}.dalby.ts.net`
          ? route.continue()
          : route.abort();
      });
      const page = await context.newPage();
      const http = [];
      const scripts = [];
      page.on("requestfinished", (request) => {
        if (request.resourceType() === "script") {
          scripts.push(
            (async () => {
              const response = await request.response();
              if (!response.ok()) return false;
              const bundle = await response.body();
              return [apiKey, ...serverSecrets].some((secret) =>
                bundle.includes(secret),
              );
            })().catch(() => false),
          );
        }
      });
      page.on("response", (response) => {
        const path = new URL(response.url()).pathname;
        if (
          path.includes("/api/") ||
          path === "/version" ||
          response.status() >= 400
        ) {
          http.push(
            `${response.request().method()} ${response.status()} ${path}`,
          );
        }
      });
      try {
        page.on("pageerror", (error) =>
          console.error(`${name}: ${redact(error.message)}`),
        );
        const origin = `https://${name}.dalby.ts.net`;
        await setup(name, page, origin);
        if (name === "headscale-web") {
          await page
            .getByText("This UI only supports Headscale 0.29.x.")
            .waitFor();
          console.log(
            `${name}: native connection rejected this Headscale version`,
          );
          continue;
        }
        if (name === "headplane") {
          await page.setExtraHTTPHeaders({
            "Remote-User": "forged-owner",
            "Remote-Email": "forged-owner@example.test",
            "Remote-Name": "forged-owner",
            "Remote-Picture": "https://example.test/forged-owner",
          });
        }
        if (name !== "headscale-munmun") {
          const response = await page.goto(`${origin}${path}`);
          if (name === "headplane") {
            const html = await response.text();
            if (
              !html.includes("proxy:owner") ||
              html.includes("forged-owner")
            ) {
              throw new Error(
                "Headplane did not receive the fixed owner identity",
              );
            }
          }
        }
        if (name === "headscale-webui") {
          // Requests created before login use the old server URL until reload.
          await page.reload();
        }
        await page
          .getByText("shared-ui-state")
          .first()
          .waitFor({ timeout: 15_000 });
        if (name === "headscale-ui") {
          await page.getByRole("button", { name: "+ New User" }).click();
          const input = page.getByPlaceholder("name", { exact: true });
          await input.fill("rejected-guru-write");
          const write = page.waitForResponse(
            (response) =>
              response.url() === `${origin}/api/v1/user` &&
              response.request().method() === "POST",
          );
          await input.press("Enter");
          if ((await write).status() !== 415) {
            throw new Error(
              "Expected HTTP 415 from the upstream user-create form",
            );
          }
          console.log(`${name}: native user creation returned HTTP 415`);
        }
        if (name === "headscale-admin") {
          await page
            .getByRole("button", { name: "Create", exact: true })
            .click();
          const input = page.getByPlaceholder("New Username...");
          await input.fill("browser-headscale-admin");
          await input.press("Enter");
          await page
            .getByText("browser-headscale-admin", { exact: true })
            .first()
            .waitFor();
        }
        if (name === "headplane" && !serverOnly) {
          await page.getByRole("button", { name: "Add user" }).click();
          const dialog = page.getByRole("dialog", {
            name: "Create a Headscale user",
          });
          await dialog.getByLabel("Username").fill("browser-headplane");
          await dialog.getByRole("button", { name: "Create user" }).click();
          await page.getByText("browser-headplane", { exact: true }).waitFor();
        }
        if (name === "headcontrol" && !serverOnly) {
          await page.getByRole("button", { name: "Add User" }).click();
          const modal = page.locator("#create-user-modal");
          await modal.locator('input[name="name"]').fill("browser-headcontrol");
          await modal.getByRole("button", { name: "Create User" }).click();
          await page
            .getByText("browser-headcontrol", { exact: true })
            .first()
            .waitFor();
        }
        if (name === "headscale-panel") {
          await page
            .getByText("browser-headcontrol", { exact: true })
            .first()
            .waitFor();
        }
        if (name === "headscale-yoofi" && !serverOnly) {
          await page
            .getByRole("button", { name: "Add User", exact: true })
            .click();
          const dialog = page.getByRole("dialog", { name: "New User" });
          await dialog.locator('input[name="username"]').fill("browser-yoofi");
          await dialog.getByRole("button", { name: "Add New User" }).click();
          await page
            .getByText("browser-yoofi", { exact: true })
            .first()
            .waitFor();
        }
        if (name === "panescale") {
          await page.goto(origin);
          await page.getByText("shared-ui-node", { exact: true }).waitFor();
          await page
            .getByRole("button", { name: /shared-tagged-node/ })
            .getByText("tag:ui-test", { exact: true })
            .waitFor();
          console.log(
            `${name}: browser displays both registered machines and the node tag`,
          );
          if (!serverOnly) {
            await page.goto(`${origin}${path}`);
            await page.getByRole("button", { name: "Add user" }).click();
            const dialog = page.getByRole("dialog", { name: "Add user" });
            await dialog
              .getByLabel("Name", { exact: true })
              .fill("browser-panescale");
            await dialog.getByRole("button", { name: "Add user" }).click();
            await page
              .getByText("browser-panescale", { exact: true })
              .waitFor();
          }
        }
        console.log(
          `${name}: fresh browser displays the shared Headscale user`,
        );
      } catch (error) {
        console.error(
          name,
          redact(error.message),
          redact(page.url()),
          redact(http.join(", ")),
        );
        console.error(
          redact(
            await page
              .locator("body")
              .innerText({ timeout: 1000 })
              .catch(() => ""),
          ).slice(0, 900),
        );
        failures.push(new Error(name));
      } finally {
        const scanned = await Promise.race([
          Promise.all(scripts),
          setTimeout(2000, null, { ref: false }),
        ]);
        if (!scanned) {
          failures.push(
            new Error(`${name}: timed out checking served scripts`),
          );
        } else if (scanned.some(Boolean)) {
          failures.push(
            new Error(`${name}: credential appeared in a served script`),
          );
        }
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
