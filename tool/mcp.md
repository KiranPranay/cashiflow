# Cashi Flow over MCP

Lets an assistant ask this app's own questions instead of reading figures off
a screenshot. Five tools, all read-only:

| Tool | Answers |
|---|---|
| `get_account_balances` | every account, the totals, net worth |
| `get_monthly_expenses` | one month: spending, categories, payees, handling |
| `get_upcoming_emis` | loan instalments and card dates in the next N days |
| `get_credit_card_dues` | limits, what is owed, pools, who is owed what |
| `search_transactions` | a filtered page of transactions |

## Where it runs

On this machine, against the copy `cashi.dart pull` leaves in `.devicedata`.

It is not a door in the app. A debug receiver or a listening socket inside a
live financial app outlives the afternoon it was needed for, which is the same
reason `cashi.dart` drives the data over a cable instead. The phone holds no
INTERNET permission, listens on nothing, and does not learn to — there is a
test that fails if that changes.

So the data is as fresh as your last pull:

```bash
dart run tool/cashi.dart pull --keep-running
```

The server re-reads the boxes as it goes, so a new pull is picked up without
restarting it.

## Check it works

```bash
dart run tool/mcp_server.dart --probe
```

Asks itself every question over the protocol and prints the figures. If those
match the app, everything below is plumbing.

## Claude Desktop, and anything else local

Claude Desktop speaks stdio, which needs no port, no token and nothing
listening. In `claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "cashi-flow": {
      "command": "dart",
      "args": ["run", "tool/mcp_server.dart"],
      "cwd": "/home/pranay/projects/cashiflow"
    }
  }
}
```

Restart the app and the five tools appear. This is the setup to prefer: there
is no endpoint to secure because there is no endpoint.

## ChatGPT

ChatGPT's custom connectors only accept a **remote HTTPS URL**. A local stdio
server is not an option there, so this needs two pieces, and the second is
yours.

The first:

```bash
dart run tool/mcp_server.dart --http
```

Binds `127.0.0.1:7777` and prints a bearer token. The token is required on
every request, generated from the platform's secure RNG, and compared without
leaking where it stopped matching. Nothing on the network can reach it.

The second is a tunnel — `cloudflared`, `ngrok`, or OpenAI's own MCP tunnel if
it suits you — put in front of that port to give ChatGPT an HTTPS URL. Run it
yourself, and read what it exposes before you do, because that is the step that
turns a loopback port into a thing on the internet.

What you are exposing, if you do: read access to every figure in the tables
above, to anyone holding the token. No write path exists — the query layer
takes a snapshot, not a repository — so the worst case is disclosure, not
damage. That is still your whole financial position.

`--host 0.0.0.0` binds to the LAN instead and prints a warning saying so.
There is no TLS in here; anything in front of it has to provide that.

## What is and is not in the answers

Masked on the way out, the same rules as the Export for AI file: digit runs of
six or more keep their last four, anything with an `@` between two characters
goes whole, free text is cut at 120 characters. No API key, no notification
text, no reference numbers, no screening notes, no loan notes.

Names are a different matter and worth saying plainly. Pass
`include_holder_names: false` and the cards you rotate report as "someone
else" while the debt stays. That flag does **not** cover loan names and
lenders: a loan called "Repaid Sriram and Nithin" goes out as it is written,
because who a debt is owed to is most of what a debt is. Rename the loan if
that is not what you want.

Entity ids go out unmasked. They are millisecond stamps, an assistant needs
them to tie a payment to an account, and they say nothing about a bank.

## Figures, not opinions

Nothing here recomputes anything. Spending comes from `countsAsSpending`, card
debt from `owedOn`, loan standing from the loan's own schedule — the same
functions the screens call. An answer that disagreed with the app would be the
wrong one, and a figure quoted by an assistant is exactly the figure nobody
checks.

Card statements are the one thing it cannot answer. Those live in Card Ledger,
keyed to what the bank asked for; these figures come from the payments the app
watched go past. Two different numbers, allowed to differ, so every card answer
says which one it is.
