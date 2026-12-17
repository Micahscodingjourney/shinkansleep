# How Japanese Shinkansen ticketing works: research for the booking prototype

Retrieved 2026-12-17. Scope is the Tokaido/Sanyo corridor (Tokyo–Hakata), with Tokyo→Kyoto as the main case.
Every number has a source URL. "Derived" means computed from published numbers, and the calculation is shown.
Machine-readable fares: `research/fare-anchors.json` (63 anchors).

Source notes:
- Most official JR Central fare tables are images or PDFs. Where the official page gave no figure, I used fare-aggregator pages that reproduce the official tables (jr-shinkansen.net, tabiris.com, ekitan.com) and cross-checked them against official press releases.
- `ekitan.com/transit/article/...` and `webtan.impress.co.jp` refused the fetch. `monomoney-living.com` was blocked by its robots.txt.
- The jr-shinkansen.net summary table (`fare-nozomi.html`) is **stale for Sanyo sections**. It gives Tokyo–Hiroshima as 19,440 and Tokyo–Hakata as 23,390, but that site's own route pages give 19,760 and 23,810, and the 2026-10 press release agrees with the higher figures. Use the route pages.

---

## 1. Systems and UX flows

**MARS backend.** Every JR seat in every channel comes from MARS (JR Systems, owned by the 7 JR companies).
- About 10,000 terminals, about 8M accesses/day, about 1.9M tickets/day, 99.999% availability.
- Reservations open **1 month ahead** (10:00 JST).
- MARS 505 (2020) added ticketless and smartphone boarding.
- Source: https://en.wikipedia.org/wiki/MARS_(ticket_reservation_system). The 10:00 opening time is from https://shinkansen-ticket.com/pages/how-difficult-is-it-for-a-foreigner-to-buy-shinkansen-tickets and https://tabiris.com/archives/purakoma.

**One rail network, several storefronts.** There is no single app (https://japanunravelled.substack.com/p/railways-unravelled-navigating-japans):

| Storefront | Owner | Coverage and notes |
|---|---|---|
| **EX: SmartEX (free) and Express Reservation (EX予約, ¥1,100/yr)** | JR Central / JR West / JR Kyushu | Tokaido–Sanyo–Kyushu Shinkansen only. Ticketless with a linked IC card. |
| **e5489 / JR-WEST ONLINE** | JR West | Shinkansen plus conventional limited expresses. Historically paper pickup at machines. |
| **Eki-net** | JR East | Tohoku, Joetsu, Hokuriku and other eastern Shinkansen. "Shinkansen eTicket" gives ¥200 off reserved seats, and you board by tapping a linked Suica (https://www.jreast.co.jp/en/ticketless/). Also offers a QR "eki-net Q ticket" (Tohoku/Tokyo area only from 2025-10-01) and "Touch de Go!" walk-up non-reserved travel paid from Suica balance. |
| **Klook and other resellers** | Third party | Fulfilment fee; no seat choice. |
| **JR Pass** | Tourist pass | Seats reserved separately. |

**EX app booking flow** (https://smart-ex.jp/reservation/reserve_smart/app/):
1. Log in (Face ID).
2. Choose 新幹線予約 (book a Shinkansen).
3. Enter conditions: date, depart/arrive time, from/to, number of passengers. Optional seat type: oversized-baggage, S Work, wheelchair, kids car. Options for round trip and "no transfer".
4. Pick a train from a list with ○/△/× availability.
5. Pick the product and class.
6. Pick a seat: window/aisle preference, or car plus seat on a seat map.
7. Pay with 3-D Secure.
8. Confirmation email, plus a "swap from/to" button to book the return.
9. Check the IC-card status: 指定済 (card assigned) means you can tap the gate.

Note: this is 8–9 screens before the seat map, and nothing considers your door-to-door trip.

**Ticketless boarding**
- Link up to 5 IC cards (Suica/PASMO/ICOCA, including mobile) and tap the Shinkansen gate (https://atadistance.net/2024/08/21/suica-app-ex-reservation/).
- Failure mode: the IC card ID changes when a plastic card moves to Apple Wallet, which silently breaks the link. Apple Pay can't pay in the EX app.
- Since 2026-09-15 the seat slip (ご利用票) shows in the EX app as a "seat guide" with a push notification at the gate, and platform info from October. Paper slips at gates end in Feb 2027. EX-IC cards stop working in summer 2027.
- SSO with e5489 via WESTER ID started 2026-10-20.
- Source for the last three points: https://www.itmedia.co.jp/mobile/articles/2608/06/news085.html
- JR West's WEST QR only works in a live app (no screenshots) and covers HARUKA/Kansai passes, not the Tokaido line (https://www.westjr.co.jp/global/en/ticket/westqr/).

**Changes and refunds (EX)**
- Changes are free and **unlimited** before the booked train departs, as long as you haven't passed the gate or picked up paper. The new date must be within 3 months (https://smart-ex.jp/reservation/change/).
- An early-booking (早特) product keeps its discount if the new train still meets the product's conditions; otherwise you pay the difference to a normal product.
- During delays the app shows **predicted** times. You can book until 5 min before the predicted departure, and change until the predicted departure. A "割引引継" (discount carry-over) icon allows a train-only change without a price difference. Push alerts fire at 5/10/30-min delay (https://smart-ex.jp/reservation/guide/delay_reserve/).
- Refunds go up to scheduled departure (non-reserved: 23:30 on the travel day). If you don't travel, the system auto-charges a fixed amount the next day. During large disruptions it offers fee-free refunds (https://smart-ex.jp/reservation/guide/cancel/). Product refund fee is ¥320 (https://smart-ex.jp/product/hayatoku1/).

**Paper tickets**
- One free change before departure. After that you must refund and rebuy.
- Missed train: you may ride the non-reserved cars of a later train the same day (https://jr-shinkansen.net/articles/change/).
- Refund fees: ¥220 for fare or non-reserved tickets. ¥340 for reserved tickets up to 2 days before. 30% (minimum ¥340) from the day before (https://www.jreast.co.jp/en/kippu/22.html).

**Planners vs booking.** Navitime "Japan Travel" plans routes (pass coverage, car position, crowding, delay detours, 13 languages, 4.7★) and sells some Shinkansen tickets (https://apps.apple.com/app/id686373726). Planners and booking engines are still separate apps.

**Seat selection and Fuji side**
- Westbound from Tokyo, Fuji is on the **right**: seat **E** in ordinary cars, **D** in Green (2+2). Eastbound it is seat A.
- It appears about 40–45 min after Tokyo, near Shin-Fuji (Mishima–Shin-Fuji–Shizuoka), for roughly 5–7 min.
- Best visibility is Dec–Feb, around 06:00–08:00; summer is worst.
- Source: https://www.jrpass.com/blog/mount-fuji-from-the-shinkansen-which-side-which-seat-and-when-to-look?c=USD. No official app exposes this.

## 2. Fares (Tokaido, current as of 2026-12-17)

**Structure.** Total = base fare (運賃, by operating km) + limited express fee (特急料金).

Tokyo→Kyoto (https://ekitan.com/transit/shinkansen/section/sf-2590/st-5198):

| Component | Yen |
|---|---|
| Base fare (all trains) | 8,360 |
| Express fee, Nozomi reserved | 5,810 |
| Express fee, Hikari/Kodama reserved | 5,490 (Nozomi surcharge = +320) |
| Express fee, non-reserved (any train) | 4,960 |
| Green total, Nozomi / Hikari | 19,040 / 18,720 |

The Green express-plus-Green component is 10,680 (Nozomi) or 10,360 (Hikari). Derived Green fee: 5,400 = 10,680 − (5,810 − 530).

Nozomi from Tokyo, regular season (https://jr-shinkansen.net/fare-nozomi.html; Tokaido rows only, which match other sources):

| To | Base fare | Reserved express | Non-reserved express | Reserved total |
|---|---|---|---|---|
| Nagoya | 6,380 | 4,920 | 4,180 | **11,300** |
| Kyoto | 8,360 | 5,810 | 4,960 | **14,170** |
| Shin-Osaka | 8,910 | 5,810 | 4,960 | **14,720** |

Sanyo, current: Tokyo–Hiroshima 19,760 reserved / 18,380 non-reserved / 27,020 Green (https://jr-shinkansen.net/articles/tokyo-hiroshima/). Tokyo–Hakata 23,810 / 22,220 / 31,070 (https://jr-shinkansen.net/articles/tokyo-hakata).

**Seasons**
- Since boarding on 2023-04-01, JR Central, West, Shikoku and Kyushu use 4 seasons on **reserved and Green** fees: off-peak −200, busy +200, peakest +400 (GW, Obon, New Year) (https://www.watch.impress.co.jp/docs/news/1450814.html).
- Example: Tokyo–Shin-Osaka Nozomi on Aug 16 (peakest) costs 15,120, and 14,720 on Aug 17. Non-reserved is the same all year.
- Nozomi runs **all-reserved** at peaks. For example, 2026-12-25 to 2027-01-05 has no non-reserved cars (https://www.westjr.co.jp/press/article/2026/10/02/items/261002_00_press_exhayatoku.pdf).
- JR Central's season calendar is published as images (https://railway.jr-central.co.jp/highpeak/), so the engine's date→season table has to be a model.

**Children** (https://jr-shinkansen.net/articles/child-fee/)
- Ages 6–11 (elementary school) pay half.
- Halve the fare and the express fee separately, dropping the 5-yen remainder.
- **No child discount on the Green fee.**
- Up to 2 preschoolers per paying passenger ride free unless they occupy a reserved seat.

**Round-trip discount abolished.** The 10% discount on trips over 600 km one way, and round-trip tickets themselves, ended **2026-03-13** (https://www.watch.impress.co.jp/docs/news/2053607.html). It wouldn't have applied to Tokyo–Kyoto (513.6 km) anyway.

**Tokyo→Kyoto products (adult, regular season)**

Sources: https://shinkansen.tabiris.com/tokyo_kyoto.html, https://tabiris.com/archives/tokyo-kyoto-kakuyasu/, https://tabiris.com/archives/shinkansen-tokyo-kyoto2026/

| Product | Train / seat | Yen | Conditions |
|---|---|---|---|
| Standard ticket | Nozomi reserved | **14,170** | Paper or e-ticket. 1 free change. |
| Standard ticket | Hikari/Kodama reserved | 13,850 | |
| Standard ticket | Non-reserved | 13,320 | Nozomi cars 1–2 only |
| Standard ticket | Green, Nozomi / Hikari | 19,040 / 18,720 | |
| SmartEX | Nozomi / Hikari reserved | 13,970 / 13,650 | Free signup. −200 on reserved. Non-reserved 13,320. Unlimited free changes. |
| EX予約 (¥1,100/yr) | Nozomi / Hikari reserved | 13,680 / 13,360 | Non-reserved 13,070 |
| EX早特21 | Nozomi reserved | **12,430** | Book 1 month to 21 days ahead. Limited seats. Not available at GW/Obon/New Year. 1–6 pax. No train changes: refund (¥320) and rebook. Delay over 2h refunds a fixed amount. (https://smart-ex.jp/product/hayatoku21/) |
| EX早特7 | Hikari/Kodama reserved | 11,940 | Book 7+ days ahead |
| EXファミリー早特7 | Hikari/Kodama reserved | 11,450 | 2+ pax, Sat/Sun/holidays, 7+ days ahead |
| EX早特3 (Green) | Green, Nozomi / Hikari / Kodama | 16,010 / 14,120 / 13,320 | Book 3+ days ahead |
| ぷらっとこだま (Platt Kodama, JR Tokai Tours) | Kodama reserved | 10,960–12,660 | Day tiers A Mon–Thu, B Fri, C weekend/holiday, D peak. Green 12,220–13,960. Online by 23:30 the day before. No train/date changes. Cancellation fee 20–50% from 10 days out. Drink or local coupon. Excluded Dec 26–Jan 4. (https://tabiris.com/archives/purakoma) |
| EX早特 New Year sale | Nozomi reserved | 12,000 | 2+ pax. Travel Jan 2–4 2027 westbound. Sales end 40 days before. |
| Supreme Class Cabin | Private room | 41,230–60,240 | Car 10 single to car 7 double, depending on train. Online only. (https://jr-shinkansen.net/articles/tokyo-kyoto/) |

- **EX早特1:** book 6 days to 1 day ahead, non-reserved Hikari/Kodama. Only on short sections (e.g. Maibara–Kyoto 1,940), **not Tokyo–Kyoto** (https://www.watch.impress.co.jp/docs/news/2081641.html).
- The old "EX早特21 only on 6 o'clock Nozomi" rule (and the 2022 "ワイド" variant, https://smart-ex.jp/topics/detail/?id=647) is superseded. The current page lists no time-band restriction, only limited seats per train.
- New in 2026: EX U22 and EX 65+ (65+ Mon–Thu only) from 2026-10-01, verified via My Number Portal (https://www.itmedia.co.jp/mobile/articles/2608/06/news085.html). e特急券 ends after rides on 2027-03-31.

**Upcoming changes (announced 2026-10-16)**

Sources: https://www.traicy.com/posts/20261016385043/, https://www.westjr.co.jp/press/article/2026/10/16/items/261016_00_press_exyoyaku.pdf

- Nozomi/Mizuho reserved fees rise for **purchases from 2027-07-01**:

  | Section | New fare | Increase |
  |---|---|---|
  | Tokyo–Nagoya | 11,880 | +580 |
  | Tokyo–Shin-Osaka | 15,420 | +700 |
  | Tokyo–Okayama | 18,530 | +760 |
  | Tokyo–Hiroshima | 20,620 | +860 |
  | Shin-Osaka–Hakata | 16,300 | +280 |

- **Green fees** on all trains rise for rides from **2027-12-15**. Example: Tokyo–Shin-Osaka 23,290 (+3,700).
- Non-reserved fees are unchanged.
- EX予約 Tokyo–Shin-Osaka goes from 14,230 to 14,930. Kyoto figures are not yet published, so the engine should stay on current fares and flag the July 2027 change.

**Supreme Class (from 2026-10-01)** (https://www.travelvoice.jp/20260709-160142)
- Private rooms: car 7 for 2 people, car 10 for 1. The door unlocks with the linked IC card.
- About 12 round trips a day at launch. Supreme Class Seat (6 per trainset) comes in FY2027.
- Tokyo–Shin-Osaka from 60,500 (car 7) / 42,100 (car 10). Tokyo–Hakata from 90,220 / 63,620.

**S Work car, car 7.** The S Work P seat costs extra: +1,200 at launch, reportedly +2,000 since 2025 (https://travel.watch.impress.co.jp/img/trw/docs/1537/506/html/17_o.jpg.html, headline only, so low confidence).

**Oversized baggage (since 2020-05)**
- Applies to bags with 3 sides summing over 160 cm and up to 250 cm.
- The bag needs a reserved "特大荷物スペースつき座席": the last row of each reserved or Green car, except cars 7 and 11.
- Bringing one without a reservation costs **¥1,000** on board.
- Not available in non-reserved, S Work or kids cars.
- Sources: https://smart-ex.jp/reservation/reserve_smart/oversized-baggage/, https://www.jr-odekake.net/railroad/train/n700_16/

**Delay refund**
- If the train reaches **your** destination 2h or more late, the **express fee** (not the base fare) is refunded in full. This covers non-reserved too. Claim within 1 year.
- If you're forced from a reserved seat into non-reserved, half the fee is refunded.
- If the trip is cancelled before departure, everything is refunded.
- Source: https://news.mynavi.jp/article/shinkansen-17/
- EX discount products refund a fixed per-section amount automatically (https://smart-ex.jp/product/hayatoku21/).

## 3. Timetable and train facts

- **Nozomi frequency.** Up to 12 per hour since spring 2020 (https://tabiris.com/archives/nozomi12/). 13 per hour at peaks from **March 2026** (Tokyo departures 7–10h) (https://tabiris.com/archives/tokaido-dia202603/), expanded on 2027-03-13 (https://www.traicy.com/posts/20261211395918/). Before 2020 the pattern was 10 Nozomi + 2 Hikari + 3 Kodama per hour. Model 2 Hikari + 2–3 Kodama per hour.
- **Tokyo→Kyoto running times** (https://ekitan.com/transit/shinkansen/section/sf-2590/st-5198, 2026-12-18 timetable):
  - First train: Nozomi 1 at 06:00, arriving 08:08 (2h08).
  - Nozomi usually 2h11–2h15.
  - Hikari about 2h40–2h51 (e.g. 18:03→20:54).
  - Kodama about 3h37–3h40.
  - The 18:00 hour has about 8 Nozomi departures from Tokyo.
- **Last train.** The last Tokyo→Shin-Osaka Nozomi leaves at **21:24**; later trains terminate at Nagoya (https://tabi-mag.jp/tokyo-osaka/).
- **Non-reserved cars.** Since **2025-03-15**, Nozomi has non-reserved seats in **cars 1–2 only**; car 3 became reserved (+85 reserved seats) (https://trafficnews.jp/post/529951).
- **16-car N700S layout** (https://www.jr-odekake.net/railroad/train/n700_16/):
  - Cars 8–10 Green (2+2, A-B / C-D).
  - Ordinary cars 3+2 (A-B-C / D-E).
  - Car 7 is S Work. Some A/C seats are S Work P seats with a partition at B.
  - Car 11 has wheelchair spaces.
  - Oversized-baggage seats are the last row of each reserved car, except cars 7 and 11.
  - Supreme Class is in cars 7 and 10 on some sets.
  - The whole line is non-smoking.
- **Capacity.** The 1,323-seat standard is being broken by Supreme Class (https://bestcarweb.jp/feature/column/844788, title only).

## 4. Pain points

1. **Foreign cards fail 3-D Secure.** Many US/Canadian Visa and Mastercard cards fail SmartEX registration; Amex works more often (https://www.flyertalk.com/forum/japan/2137810-smartex-frustrating-experience-printerfriendly.html).
2. **Fragmentation.** There are separate accounts per JR company, mail from different senders, and no one place to see all bookings. Eki-net pickup is only possible in JR East territory. Some transfer routes must be split (https://shinkansen-ticket.com/pages/how-difficult-is-it-for-a-foreigner-to-buy-shinkansen-tickets).
3. **App ratings are low.** SmartEX is 2.0 on Google Play and Eki-net 1.5. Complaints cover registration, login and purchase failures (same source, a reseller, so treat as anecdotal). JR is now merging logins (EX–WESTER SSO, 2026-10).
4. **Hidden or quirky search.** SmartEX hides some direct trains behind a setting. On Eki-net, the author's trick is to search from 04:00 to surface rare trains (https://japanunravelled.substack.com/p/railways-unravelled-navigating-japans).
5. **IC-link fragility.** Card IDs change when moving to Wallet, and the Suica NFC reader conflicts with QR tickets at combined gates (https://atadistance.net/2024/08/21/suica-app-ex-reservation/).
6. **Product maze.** 早特1/3/7/21, Family, U22, 65+, Platt Kodama, seasons, Supreme Class, S Work, all with different change rules. Users can't tell which is cheapest for their constraints. The e特急券 removal and the Maibara price rise were badly received (https://trafficnews.jp/post/629939).
7. **Disruption.** Ticketless users rebook easily while paper holders queue (substack, above). But rebooking is still manual: you search, pick a train and confirm, with no proactive offer.
8. **Fuji side, door-to-door timing and the wake-up alarm** are not modelled by any booking app.
9. **10:00 JST one-month-ahead sell-outs** at peaks are hard to hit from abroad (shinkansen-ticket.com, above).

## 5. State of the art elsewhere, and what to steal

- **Trainline (Dec 2025)** (https://railway-news.com/trainline-rolls-out-suite-of-new-features-in-largest-update-yet/):
  - *Travel Forecast*: proactive warning that your train is likely to be delayed or cancelled.
  - Live train map.
  - *Delay Repay* alerts with pre-filled claims.
  - *Train Swap* with live updates.
  - AI Travel Assistant: over 1M conversations, but it is a chat.
- **United Airlines**: automatic rebooking plus vouchers in the app. Since 2026-09 it also does automatic standby for up to 3 earlier flights while keeping the confirmed seat, and texts you when one opens (https://www.futuretravelexperience.com/2026/09/united-airlines-launches-automated-earlier-flight-standby-feature-for-disrupted-customers/).
- **DB Navigator Komfort Check-in**: tap once in your seat and no ticket inspection is needed (https://int.bahn.de/en/booking-information/komfortcheckin). The Japanese equivalent is gate tap plus a seat guide.
- **Hopper**: "buy now / wait" prediction from historical data. Claims 95% accuracy and 90% of bookings come via alerts (https://d3.harvard.edu/platform-digit/submission/to-wait-or-not-to-wait-hopper-takes-the-guesswork-out-of-flight-purchases/). Shinkansen prices are deterministic, so the Japanese version predicts **sell-out and quota** risk, not price.
- **Navitime**: car position, crowding forecast and delay detours, but no planning for the time before the trip starts.

**AI that is useful, not a chatbot**
1. **One-line intent.** For example: "Kyoto Saturday, 2 people, see Fuji, at Fushimi Inari by 11". This becomes a structured, editable trip, with dates resolved in code.
2. **Product optimizer.** Given constraints and change-flexibility needs, it picks the cheapest valid product (早特21 vs SmartEX vs Platt Kodama) and explains the trade-off in one line, e.g. "save ¥1,740 but no changes".
3. **Door-to-door plan with the wake alarm.** It works backwards from the destination POI: last mile, then train, then first mile, then prep. It sets the Shinkansleep alarm, which no competitor does.
4. **Seat intelligence.** Fuji side (E westbound, D in Green), the car nearest the exit or transfer, a quiet car, oversized-bag rows, and keeping a group together.
5. **Proactive disruption agent.** When the delay prediction worsens, it pre-computes rebook options within the free-change rules. With one tap, the alarm shifts and the user sleeps longer. It also flags a 2h refund the user is entitled to, Trainline-style.
6. **Watchers.** It watches early-discount quota or a sold-out train and notifies the user, in the style of United's standby.
7. **Peak-calendar coach.** "Leave Aug 17 instead of Aug 16: ¥400 less per adult, and non-reserved cars run."

## 6. Implications for our prototype

- Price = base fare + express fee. Season shifts apply to reserved and Green only (−200 / +200 / +400). Non-reserved is flat.
- Children pay half per component, rounded down to 10 yen, and the full Green fee.
- Nozomi non-reserved is **cars 1–2** (not 1–3). No non-reserved cars on peakest days.
- Fuji: seat E westbound, A eastbound. In Green, D westbound, A eastbound. About 40–45 min out of Tokyo.
- Oversized-baggage seats: last row of each reserved or Green car except cars 7 and 11. Unreserved oversized bag costs ¥1,000.
- Change rules:
  - smartex / ex-reserve: unlimited free changes before departure.
  - standard: 1 free change.
  - ex-hayatoku-21: no change; refund ¥320 and rebook.
  - platt-kodama: no change, percentage cancellation fees.
- Delay of 2h or more at the destination: refund the express fee only.
- Treat EX早特21 as limited quota (seeded), with blackout at GW/Obon/New Year. Supersede the CONTRACT's "06:00–06:59" rule.
- Round-trip discount: none (abolished 2026-03-13).
- Show "fares rise 2027-07-01" for travel booked after that date.
- Timetable: first train 06:00 (Nozomi 1, Tokyo→Kyoto 2h08), Nozomi 2h11–2h15, Hikari about 2h40–2h50, Kodama about 3h37–3h40. Up to 12–13 Nozomi per hour. Last Shin-Osaka Nozomi 21:24.

**Fare anchor table: Tokyo→Kyoto, adult, regular season** (full list in `research/fare-anchors.json`)

| Product | Seat | Yen | Source |
|---|---|---|---|
| standard (Nozomi) | reserved | **14,170** | https://jr-shinkansen.net/fare-nozomi.html |
| standard (Hikari/Kodama) | reserved | 13,850 | https://shinkansen.tabiris.com/tokyo_kyoto.html |
| standard | non-reserved | 13,320 | https://ekitan.com/transit/shinkansen/section/sf-2590/st-5198 |
| standard (Nozomi / Hikari) | Green | 19,040 / 18,720 | https://jr-shinkansen.net/articles/tokyo-kyoto/ |
| standard Nozomi, off-peak / busy / peakest | reserved | 13,970 / 14,370 / 14,570 (derived) | https://www.watch.impress.co.jp/docs/news/1450814.html |
| smartex (Nozomi / Hikari) | reserved | 13,970 / 13,650 | tabiris tokyo_kyoto |
| ex-reserve (Nozomi / Hikari / non-reserved) | | 13,680 / 13,360 / 13,070 | tabiris tokyo_kyoto |
| ex-hayatoku-21 (Nozomi) | reserved | 12,430 | tabiris tokyo_kyoto |
| ex-hayatoku = EX早特7 (Hikari/Kodama) | reserved | 11,940 | tabiris tokyo_kyoto |
| EXファミリー早特7 | reserved | 11,450 | tabiris tokyo_kyoto |
| ex-green-hayatoku = EX早特3 (Nozomi / Hikari / Kodama) | Green | 16,010 / 14,120 / 13,320 | https://tabiris.com/archives/tokyo-kyoto-kakuyasu/ |
| platt-kodama | reserved | 10,960–12,660 | https://tabiris.com/archives/purakoma |
| platt-kodama | Green | 12,220–13,960 | https://tabiris.com/archives/purakoma |
| components | | base fare 8,360; Nozomi reserved fee 5,810; Hikari 5,490; non-reserved 4,960 | ekitan |

Other anchors:

| Section | Standard reserved | Non-reserved | Green | Other products |
|---|---|---|---|---|
| Tokyo–Nagoya | 11,300 | 10,560 | | |
| Tokyo–Shin-Osaka | 14,720 (peakest 15,120) | 13,870 | 19,590 (derived) | SmartEX 14,520, EX予約 14,230 |
| Tokyo–Hiroshima | 19,760 | 18,380 | 27,020 | SmartEX 19,560, EX予約 19,180, 早特21 15,390 |
| Tokyo–Hakata | 23,810 | 22,220 | 31,070 | SmartEX 23,610, EX予約 23,160, 早特21 17,920 |
