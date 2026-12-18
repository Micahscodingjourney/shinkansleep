/**
 * Public pages the App Store listing links to: the privacy policy and the support page.
 * Served by the delay server itself so the app needs no separate website.
 * Set SUPPORT_EMAIL to show a contact address on both pages.
 */

const style = `
  ul{padding-left:22px} li{margin:4px 0}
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
    `<h1>Privacy Policy</h1><p class="muted">Shinkansleep · last updated 18 December 2026</p>
<p>Shinkansleep is an alarm that rings later when your train is confirmed delayed. It is built to know as little about you as possible. There are no accounts, no ads, no analytics and no tracking.</p>
<h2>What stays on your iPhone</h2>
<p>Your alarms, train plans, settings, wake journal and ticket scans are stored only on your device (and your Apple Watch, if you use it). These optional features also work only on your device, and nothing they read is sent to us:</p>
<ul>
<li><b>Location</b> (leave-home reminders): your home and station are kept on your iPhone to time “Time to leave”.</li>
<li><b>Calendar</b>: the first event of your day is read so extra sleep never makes you late. The app never changes your calendar.</li>
<li><b>Apple Health</b> (smart wake): sleep stages and heart rate are read, never written.</li>
<li><b>Camera</b>: a ticket or departure board is read on your iPhone; the picture is not saved.</li>
<li><b>Microphone and speech recognition</b> (platform mode, train nap): announcements are turned into text on your iPhone. Audio is never recorded or sent.</li>
<li><b>Motion</b> (train nap): used to count stations and feel the train slow down.</li>
</ul>
<h2>What the app sends to our server</h2>
<p><b>Delay alerts.</b> If you allow notifications, the app sends an Apple push token and, for each alarm you have turned on, the train line and your normal wake-up time. The server uses this only to wake the app when your line is delayed. It is not linked to your name, Apple ID or any other identity, is kept in memory only, and is deleted when you turn your alarms off.</p>
<p><b>Rider reports.</b> If you send a report (for example “not moving” or “got a seat”), the server stores the line, the kind of report, the station you entered and the time, together with a one-way hash of a random number made when the app was installed. That number is not linked to you or your push token. Reports are deleted after 90 days at most; seat reports only feed anonymous counts.</p>
<p><b>Lookups.</b> To show line status, forecasts, seat odds, fares and the last train, the app asks our server about the lines and stations you chose. These requests are answered and not stored. Like any web server, it briefly sees your IP address to answer and to limit abuse; we don't store it.</p>
<h2>Weather</h2>
<p>When the Live Tokyo weather background is on, the app asks <a href="https://open-meteo.com">Open-Meteo</a> for the current weather in Tokyo. It sends no information about you or your location.</p>
<h2>Service providers</h2>
<p>Our server runs on Render. To explain disruptions it may send public operator notices (never anything about you) to Anthropic's Claude.</p>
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
<p>Live delays come from the operators' own public service status: every Shinkansen line (JR East, JR Central, JR West, JR Kyushu and JR Hokkaido) and Tokyo-area JR, Tokyo Metro, Toei and private lines. If a line's status can't be read, your alarm rings at your normal time.</p>
<h2>My alarm didn't move</h2>
<p>Check that Alarms and Notifications are allowed in Settings, and that the delay was at least 10 minutes. Use Settings → Demo delay to see the feature work without a real delay.</p>
${contact(email)}
<p><a href="/privacy">Privacy Policy</a></p>`,
  );
}
