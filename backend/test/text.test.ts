import { describe, expect, it } from "vitest";
import { classifyText, extractDelayMinutes } from "../src/providers/text.js";

describe("extractDelayMinutes", () => {
  it.each([
    ["Trains are delayed by up to 40 minutes.", 40],
    ["Delays of 30 minutes or more are expected.", 30],
    ["delayed by about 1 hour", 60],
    ["delays of up to 1 hour 20 minutes", 80],
    ["delays of up to 2 hours and 5 minutes", 125],
    ["delayed 15 min", 15],
    ["Some trains delayed up to 25 minutes, others up to 50 minutes", 50],
    ["最大40分の遅れ", 40],
    ["３０分以上の遅れ", 30],
    ["1時間20分程度の遅れ", 80],
  ])("%s → %i", (text, want) => {
    expect(extractDelayMinutes(text)).toBe(want);
  });

  it("returns null without a number", () => {
    expect(extractDelayMinutes("Some trains are delayed.")).toBeNull();
    expect(extractDelayMinutes("")).toBeNull();
  });
});

describe("classifyText", () => {
  it.each([
    ["Normal operation", "normal"],
    ["Trains are running normally.", "normal"],
    ["There are no delays.", "normal"],
    ["Delay. Some trains are delayed by up to 40 minutes.", "delayed"],
    ["Service suspended between Omagari and Akita.", "suspended"],
    ["Operations have been suspended; trains delayed.", "suspended"],
    ["Some trains will be cancelled.", "suspended"],
    ["Some trains will be operated with a reduced number of cars.", "notice"],
    ["運転見合わせ", "suspended"],
    ["遅れが発生しています", "delayed"],
    ["平常運転", "normal"],
    ["", "unknown"],
  ])("%s → %s", (text, want) => {
    expect(classifyText(text)).toBe(want);
  });
});

describe("classifyText — Tokyo subway / private line wording", () => {
  it.each([
    ["現在、平常どおり運転しています。", "normal"],
    ["Trains are operating normally.", "normal"],
    ["現在、１５分以上の遅延はありません。", "normal"],
    ["Currently, there are no delays of 15 minutes or more.", "normal"],
    ["運転を再開しましたが、ダイヤが乱れています。", "delayed"],
    ["Train schedules are disrupted due to an earlier accident.", "delayed"],
    ["全線で運転を見合わせています。", "suspended"],
  ] as const)("%s → %s", (text, want) => {
    expect(classifyText(text)).toBe(want);
  });
});
