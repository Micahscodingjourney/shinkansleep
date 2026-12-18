Hand-made ODPT API v4 fixtures for the seat model (`backend/src/seats/odpt.ts`). They follow the
published schemas of `odpt:Railway`, `odpt:PassengerSurvey` and `odpt:StationFacility` but the
numbers and platform positions are illustrative, not real survey data (the dev container cannot
reach odpt.org). Each file also holds a few malformed items the parsers must skip.
