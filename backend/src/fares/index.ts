// Wave 3 (report): fares and commuter-pass prices (docs/WAVE3.md §6).
export { registerFareRoutes } from "./routes.js";
export { FaresService, isFareStation } from "./service.js";
export { JR_TABLE_VERSION, jrFare, jrShortestKm } from "./jr.js";
export type { FareOptionJson, FaresJson, CommuterPassJson } from "./types.js";
