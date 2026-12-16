# AI research notes

Date: 2026-12-15. Author: AI research lead (Claude). Feeds [`../AI.md`](../AI.md).

Rules for this file: every claim below cites a page that was opened on 2026-12-15 (fetch
timestamps are from the fetch tool's stored copies). Claims from memory that could not be
verified in this session are marked **unverified**. Implementers must confirm exact Swift
signatures in Xcode 26/27 before coding; doc pages changed between iOS 26.0, 26.4 and 27.

## 1. Apple Foundation Models framework

Sources opened:
- https://developer.apple.com/documentation/foundationmodels.md
- https://developer.apple.com/tutorials/data/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window.md
- https://developer.apple.com/documentation/foundationmodels/generable.md
- https://developer.apple.com/documentation/foundationmodels/expanding-generation-with-tool-calling.md
- https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel.md
- https://developer-mdn.apple.com/ios/whats-new/
- https://pr-mlr-shield-prod.apple.com/research/apple-foundation-models-2025-updates

Findings:
- **Context window: 4096 tokens per `LanguageModelSession`** (TN3193). Instructions, prompts,
  tool schemas, tool inputs/outputs, `@Generable` schemas and all responses count against it.
  Latin text is about 3-4 characters per token; **Japanese is about 1 character per token**, so
  a Japanese briefing costs roughly 3x the tokens of the English one.
- `SystemLanguageModel.tokenCount(for:)` counts tokens for instructions, prompts, tools, schemas
  and transcript entries (added in 26.4 per TN3193 revision history). `contextSize: Int` exists on
  `SystemLanguageModel` (availability of that property per OS version: check in Xcode).
- TN3193 guidance we adopt: give the model at most **3-5 tools**; keep tool and `@Guide`
  descriptions to a short phrase; when the model should always have some information, run the
  tool yourself and put its output in the prompt instead of offering a tool; split big tasks
  over several sessions; use `@Guide(.maximumCount(n))` on arrays; use
  `maximumResponseTokens` only as a runaway guard because hard truncation produces broken text.
- Exceeding the window throws `LanguageModelSession.GenerationError.exceededContextWindowSize`
  (TN3193, iOS 26 naming). The `Generable` page (27 docs) names `LanguageModelError.contextSizeExceeded(_:)`.
  Handle both names behind `#available`.
- `SystemLanguageModel.default.availability` returns `.available` or
  `.unavailable(reason)` with reasons including `.deviceNotEligible` and `.modelNotReady`
  (example on the `SystemLanguageModel` page). `isAvailable: Bool` also exists.
  `.appleIntelligenceNotEnabled` is a reason we expect from memory (**unverified** on the opened page:
  the example uses `case .unavailable(let other)` as the catch-all).
- `supportedLanguages: Set<Locale.Language>` and `supportsLocale(_:) -> Bool` exist. Japanese:
  Apple's 2025 model report evaluates Japanese in its multilingual "PFIGSCJK" group and says the
  models are designed for 15 languages. **Whether `ja` is in `supportedLanguages` on a given
  device/OS is a runtime check**; the design never assumes it.
- On-device model: about 3B parameters, 2-bit QAT decoder weights, 8-bit KV cache. Guided
  generation is enforced by OS-level **constrained decoding** plus post-training on the format,
  "aiming to guarantee" output matches the schema (2025 model report). Tool calling supports
  parallel and serial calls. Apple says it is not designed as a general-knowledge chatbot.
- Three on-device model versions exist: 26.0-26.3, 26.4 and 27.0 (`SystemLanguageModel` page).
  Prompts must be versioned and evaluated per model version (page links "Updating prompts for
  new model versions"). `SystemLanguageModel.variant` exposes which variant backs the instance.
- `@Generable` / `@Guide`: e.g. `@Guide(description: "...", .count(4))`, `.range(1...6)`,
  `.maximumCount(_:)`; `GenerationID`; `PartiallyGenerated` for streaming. `DynamicGenerationSchema`
  builds schemas at runtime (we use it to constrain station names to OCR candidates).
- `Tool` protocol: `name`, `description`, `@Generable struct Arguments`, `func call(arguments:)
  async throws -> Output` where output can be `String`, `GeneratedContent` or any `@Generable`.
  `call` may run concurrently. Tools are passed at session creation:
  `LanguageModelSession(tools: [...], instructions: "...")`. Errors surface as
  `LanguageModelSession.ToolCallError` (`.tool.name`, `.underlyingError`); the transcript rolls back
  unless `transcriptErrorHandlingPolicy` says otherwise.
- `GenerationOptions(toolCallingMode: .required | .allowed | .disallowed)`; with `.required`
  you must provide an exit condition (throw, or switch mode through a `DynamicProfile`).
  `DynamicProfile`, `@SessionProperty`, `.onToolCall {}` and `.toolCallingMode(...)` appear in the
  current docs; they are new API (iOS 27 per WWDC26 links, **exact availability unverified**).
- `session.transcript` entries: `.instructions`, `.prompt`, `.toolCalls`, `.toolOutput`,
  `.response`, `.reasoning`. We log tool-call traces from it for evals.
- iOS 27 additions (whats-new page + framework index): multimodal prompts with images
  (`Attachment`, `ImageAttachmentContent`), `PrivateCloudComputeLanguageModel` (larger context,
  needs the `com.apple.developer.private-cloud-compute` entitlement; free for eligible small
  developers), a `LanguageModel` protocol so other providers' models (the page names Claude and
  Gemini) and Core AI exported models run in the same session API, dynamic profiles.
- `GenerationOptions(sampling: .greedy)` for deterministic decoding: from memory, **unverified**
  in this session.

## 2. Evaluations framework (iOS 27)

Source opened: https://developer.apple.com/documentation/evaluations/evaluating-tool-calling-behavior.md

- `struct X: Evaluation` with `dataset = ArrayLoader(samples: [ModelSample(prompt:expectations:)])`,
  `func subject(from:) async throws -> ModelSubject<String>` (capture
  `session.transcript.structuredTranscript`), `var evaluators: Evaluators`, and
  `aggregateMetrics(using:)`.
- Tool trajectories: `TrajectoryExpectation(expected:arguments:)`, `(ordered:unordered:disallowed:)`,
  `allowsAdditionalToolCalls`, `ToolExpectation`, `.anyOrder`. Argument matchers:
  `.exact`, `.oneOf`, `.range`, `.contains` (nine strategies total).
- `ToolCallEvaluator(allPass:percentagePass:)` writes `ToolsAllPass` and `ToolsPercentagePass`.
- Custom `Evaluator { input, subject in ... }` closures return `metric.passing()/failing()/ignore()`.
- Runs under Swift Testing: `@Test(.evaluates(MyEvaluation()))`, then read
  `EvaluationContext.current.result.aggregateValue(.mean(of: metric))`.
- The framework also offers model-as-judge evaluators (linked page, not opened).
- Needs a device or simulator with the model; it cannot run in our Linux CI job.

## 3. Vision text recognition (Japanese)

Sources opened:
- https://developer.apple.com/documentation/vision/recognizetextrequest.md
- https://zenn.dev/shu223/articles/textrecognition

- Swift-native `RecognizeTextRequest` (iOS 18+): `recognitionLanguages: [Locale.Language]`
  (priority order), `recognitionLevel` (`.accurate` / `.fast`), `usesLanguageCorrection`,
  `automaticallyDetectsLanguage`, `customWords: [String]`, `minimumTextHeightFraction`,
  `supportedRecognitionLanguages`; `perform(on: CGImage | Data | URL | CVPixelBuffer ...) async throws`
  returning `[RecognizedTextObservation]` (bounding box + candidates).
- Japanese is supported only at `.accurate` (added with `VNRecognizeTextRequestRevision3`, iOS 16).
  `.fast` has no `ja-JP`. Vertical Japanese text support: **unverified** (tickets print horizontally,
  so not needed).
- Plan: `.accurate`, `recognitionLanguages = [ja-JP, en-US]`, `customWords` = station and train
  names (helps word-level recognition; effect on CJK **unverified**).

## 4. HealthKit sleep stages (for smart wake)

Source opened: https://developer.apple.com/forums/thread/849362

- Apple DTS: Apple-generated sleep-stage samples are **not written incrementally** during sleep;
  they are written **in a batch after the sleep session ends** and post-processing completes.
  No public API gives real-time stages.
- Consequence for the design: an iPhone app cannot pick "the current light-sleep moment" from
  HealthKit in real time. We use past nights' stages to build a per-user prior over light sleep by
  minutes-since-onset, and use next-morning stage data as a delayed label for learning. A real-time
  version needs our own watchOS classifier (CoreMotion + heart rate) in a watch extended runtime
  session; that session type and its limits are **unverified**.
- `HKCategoryValueSleepAnalysis` stage values (`asleepCore`, `asleepDeep`, `asleepREM`, `awake`,
  `inBed`, `asleepUnspecified`): from memory (iOS 16+), **unverified** in this session.

## 5. Weather data (Open-Meteo)

Source opened: https://open-meteo.com/en/docs

- Hourly variables we use: `temperature_2m`, `precipitation`, `snowfall`, `snow_depth`,
  `wind_speed_10m`, `wind_gusts_10m`, `weather_code`.
- `forecast_days` 0-16 (default 7), `past_days` 0-92. A Historical Weather API and a
  **Historical Forecast API** exist (the latter lets us train on what the forecast said, not what
  happened, which avoids train/serve skew).
- API key needed only for commercial use. Whether an app with paid features counts as commercial:
  check the licence page before launch (**open question for the owner**). Rate limits not stated on
  the page.

## 6. Railway delay prediction literature

Sources opened:
- https://arxiv.org/html/2504.17479v1 (Stratil-Sauer and Breyer, "Probabilistic modeling of delays
  for train journeys with transfers", Linköping)
- https://arxiv.org/pdf/2609.11277 (Borin, Sant'Ana, Mahmood, "Predicting Train Delays in Finland
  Using Machine Learning and Weather Data", Univ. Oulu, Sep 2026)

- Delay distributions are strongly right-skewed (mean about 4.1 min, median about 0.5 min, max
  376 min in the Swedish data). A single lognormal misses the tail; a two-component lognormal
  mixture fits much better. Lesson: model **exceedance probabilities at thresholds**
  (P(delay >= 10/15/30)) rather than a mean delay, and treat the disruption tail separately.
- Their transfer model was "slightly too optimistic" for low-probability events: calibration of
  rare-event probabilities needs explicit checking (reliability diagrams, not just accuracy).
- Finnish XGBoost study: **derived weather categories (blizzard, heavy snow, extreme cold)
  outperformed raw instantaneous observations** (R² 0.78 vs 0.70). Gust and wind speed were nearly
  collinear (r = 0.977). Chronological 80/20 split with 5-fold time-series CV. Lesson: build
  categorical weather-event features, use time-ordered validation only.

## 7. Claude API (server-side analyst)

Source: the `claude-api` skill bundled with Claude Code (cached 2026-11-03), loaded this session.

- Model ids: `claude-opus-5-5` (default; $4/$20 per MTok), `claude-sonnet-5-5` ($2/$10),
  `claude-haiku-5-5` ($0.10/$0.50 up to 100K-token prompts). All 1M context.
- Opus 5.5: thinking cannot be disabled (adaptive; control with `output_config.effort`, default
  `medium`); **forced `tool_choice` (`any`/`tool`) returns 400**, so use `auto` + `strict: true`
  tools and steer in the prompt; no assistant prefill; no `temperature`.
- Strict tool use: `strict: true` on the tool with `additionalProperties: false` and `required`.
  Structured outputs: `output_config.format` (TS helper `zodOutputFormat`, `client.messages.parse`).
- Prompt caching: prefix match over `tools` -> `system` -> `messages`; top-level
  `cache_control: {type: "ephemeral"}`; minimum cacheable prefix 512 tokens on the Claude 5.5 models;
  verify with `usage.cache_read_input_tokens`.
- Refusal handling: check `stop_reason === "refusal"`; server-side `fallbacks: "default"` with beta
  `server-side-fallback-2026-07-01` is the recommended default for `claude-opus-5-5`.
- SDK retries (default 2) on its own; TS timeout is in milliseconds.
- Anthropic has no embeddings endpoint; dense embeddings would need another provider. We use
  lexical retrieval (BM25 over character bigrams) instead.

## 8. Techniques used from memory (standard references, not opened this session)

These are textbook methods; cited for implementers, not verified online today.
- Proportional-odds (cumulative logit) ordinal regression with interval-censored likelihood.
- Pool-adjacent-violators isotonic regression; Platt scaling.
- Venn-Abers predictors (Vovk and Petej, 2014) for calibrated probability intervals.
- Brier score, Brier skill score, expected calibration error, reliability diagrams.
- Kaplan-Meier survival estimator with right-censoring.
- Okapi BM25 (k1 = 1.2, b = 0.75), reciprocal rank fusion (k = 60).
- Linear Thompson sampling (Agrawal and Goyal, 2013) with Sherman-Morrison updates.
- Delexicalized (slot-based) NLG to prevent hallucinated values.
- Beta-Bernoulli reputation and log-odds evidence pooling.
