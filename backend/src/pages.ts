/**
 * Public pages the App Store listing links to: the privacy policy and the support page.
 * Served by the delay server itself so the app needs no separate website.
 * Set SUPPORT_EMAIL to show a contact address on both pages.
 */

const style = `
  body{font:17px/1.55 -apple-system,BlinkMacSystemFont,"Hiragino Sans",sans-serif;background:#F7F3EA;color:#1f2433;margin:0}
  main{max-width:680px;margin:0 auto;padding:40px 22px 64px}
  h1{font-size:30px;margin:0 0 4px} h2{font-size:20px;margin:28px 0 6px}
  .muted{color:#5c6173} a{color:#1F4FA0}`;

function page(title: string, body: string): string {
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title>
<style>${style}</style></head><body><main>${body}</main></body></html>`;
}

function escape(s: string): string {
  return s.replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);
}

function contact(email: string | null): string {
  if (!email) return "";
  const e = escape(email);
  return `<p>Questions? Email <a href="mailto:${e}">${e}</a>.</p>`;
}

export function privacyPage(email: string | null): string {
  return page(
    "Shinkansleep — Privacy Policy",
    `<h1>Privacy Policy</h1><p class="muted">Shinkansleep · last updated 15 December 2026</p>
<p>Shinkansleep is an alarm that rings later when your Shinkansen is confirmed delayed. It is built to know as little about you as possible.</p>
<h2>What stays on your iPhone</h2>
<p>Your alarms, train plans and settings are stored only on your device. There are no accounts, no ads, no analytics and no tracking.</p>
<h2>What the app sends to our server</h2>
<p>If you allow notifications, the app sends our delay server an Apple push token and, for each alarm you have turned on, the Shinkansen line and your normal wake-up time. The server uses this only to wake the app when your line is delayed. It is not linked to your name, Apple ID or any other identity, is kept in memory only, and is deleted when you turn your alarms off or delete the app's alarms.</p>
<p>The app also asks our server for the current status of Shinkansen lines. Like any web server, it briefly sees your IP address to answer the request; we don't store it.</p>
<h2>Weather</h2>
<p>When the Live Tokyo weather background is on, the app asks <a href="https://open-meteo.com">Open-Meteo</a> for the current weather in Tokyo. It sends no information about you or your location.</p>
<h2>Children</h2>
<p>Shinkansleep does not knowingly collect personal information from anyone, including children.</p>
<h2>Changes</h2>
<p>If this policy changes, we'll update this page and the date above.</p>
${contact(email)}`,
  );
}

export function supportPage(email: string | null): string {
  return page(
    "Shinkansleep — Support",
    `<h1>Shinkansleep Support</h1><p class="muted">Sleep longer when your Shinkansen is late.</p>
<h2>How it works</h2>
<p>Set your normal wake-up time, your train line and how much extra sleep is OK. When your line is confirmed delayed, Shinkansleep moves your alarm later, never past your latest safe wake time. With no data, old data or a suspended line, it rings at your normal time.</p>
<h2>Which lines are covered?</h2>
<p>Live delays come from JR East's public service status, which reports delays of 30 minutes or more on JR East Shinkansen lines (Tohoku, Hokkaido, Joetsu, Hokuriku, Yamagata and Akita). Other lines always ring at your normal time.</p>
<h2>My alarm didn't move</h2>
<p>Check that Alarms and Notifications are allowed in Settings, and that the delay was at least 10 minutes. Use Settings → Demo delay to see the feature work without a real delay.</p>
${contact(email)}
<p><a href="/privacy">Privacy Policy</a></p>`,
  );
}
