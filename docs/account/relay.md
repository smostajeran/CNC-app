# The Penlift AI relay

A small web service that lets a signed-in Penlift customer use Generate, and Write's
summary, without an Anthropic account. It is the only part of Penlift that holds an
Anthropic key. It lives in [`PenliftAIRelay/`](../../PenliftAIRelay) and reuses the app's
own rules from `CNCCore`, so the instructions Claude gets and the allowance are written
once.

It is built and tested. **It is not hosted anywhere yet.**

## What it does

| Call | Answer |
|---|---|
| `GET /health` | `ok`. |
| `GET /v1/customer/products/penlift/ai` | The customer's allowance: used and limit, today and this month. |
| `POST /v1/customer/products/penlift/ai/messages` | Claude's answer, streamed as it arrives. |

Both customer calls need the customer's Sasan Platform sign-in in `Authorization: Bearer`.
For each request the relay:

1. Asks the platform whose sign-in it is (`GET /v1/customer/me`). A sign-in that was
   checked is trusted for one minute, so one ended on the platform stops working here
   within a minute. If the platform cannot be reached, nothing is counted or sent.
2. Reads the request: a kind (drawing or summary) and the conversation. Anything else in
   it, such as instructions or a choice of model, is ignored.
3. Checks the allowance and the month's budget, and counts the request, on disk, before
   Claude is asked.
4. Adds Penlift's instructions and sends the request to Anthropic with its key.
5. Passes the answer on unchanged, reading the token counts as they go by, and adds the
   cost to the month.

If Claude fails, the customer is told AI is busy and the request is given back. If the
customer disconnects part-way, the request to Anthropic is stopped, the request still
counts, and the cost is estimated on the high side.

## What it keeps

One JSON file: for each customer ID, how many requests today and this month; and for each
month, the dollars spent. **Not** what was asked, what came back, the sign-in, or the key.
Its log names failures by kind (for example `claude refused a request: 401
authentication_error`) and never quotes a request.

A deleted account's counts stay under its ID, which matches nothing afterwards, and a
sign-in to it keeps working here for up to the minute the check is trusted.

The file is replaced whole on each change. That suits one running copy and some thousands
of customers. If the file is there but unreadable the relay refuses to start, because
starting from nothing would forget the month's spending.

## Settings

All from the environment. Nothing secret is in this repository.

| Name | Meaning | Default |
|---|---|---|
| `PLATFORM_URL` | The Sasan Platform's HTTPS address. Required. | none |
| `ANTHROPIC_API_KEY` | The key that pays for requests. Entered by the owner. Without it the relay runs and says AI is not set up. | none |
| `LEDGER_PATH` | The file the counts are kept in. | `/data/ledger.json` |
| `AI_DAILY_REQUESTS` | Requests per account per day (UTC). | 5 |
| `AI_MONTHLY_REQUESTS` | Requests per account per month. | 30 |
| `AI_MONTHLY_BUDGET_USD` | Spend for everyone together per month. At this, AI stops until next month. | 50 |
| `PORT`, `HOST` | Where it listens. | 8080, every interface |

The budget is worked out from token counts at $4 a million in and $20 a million out,
Claude Opus 5.5's list price. It is the relay's own sum, not Anthropic's bill. Set a
spend limit on the Anthropic account as well.

## Hosting it on Railway

Not done; each step is the owner's to approve.

1. A new service from this repository, built with `PenliftAIRelay/Dockerfile` from the
   repository root (on Railway: variable `RAILWAY_DOCKERFILE_PATH=PenliftAIRelay/Dockerfile`).
2. A volume mounted at `/data`. Without one the counts are lost on every deploy.
3. One replica only. Two would each keep their own counts.
4. `PLATFORM_URL` set; health check path `/health`.
5. The owner creates an Anthropic API key and types it into the service's
   `ANTHROPIC_API_KEY` variable.
6. The service's HTTPS address goes into `PenliftAIServiceURL` in both `Info.plist` files.

## Checks

- `swift test` in `PenliftAIRelay/`: 17 tests of who may ask, the allowance, the budget,
  what is sent to Claude and what is kept on disk.
- The built service was run on a Mac against local stand-ins for the platform and for
  Anthropic: live streaming, the daily limit, a restart, a wrong key, no key, the platform
  down, a customer disconnecting, a corrupt ledger.
- The image builds on Linux from the Dockerfile.

Not checked: a request to the real Anthropic API, the real platform, or a real deployment;
the cost of a real drawing; behaviour under many customers at once.
