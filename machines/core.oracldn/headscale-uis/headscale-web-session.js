const settingsKey = "hs-web:v1:settings";
let settings;
try {
  settings = JSON.parse(localStorage.getItem(settingsKey));
} catch {
  // Recover from a broken settings record.
}
localStorage.setItem(
  settingsKey,
  JSON.stringify({
    ...settings,
    baseUrl: location.origin,
    credentialPersistence: "session",
    updateChecksEnabled: false,
  }),
);
sessionStorage.setItem("hs-web:v1:api-key:session", "tailnet-managed");
