# Reading Cashi Flow's figures from another app

Cashi Flow will answer five questions about my finances for another app on the
same phone, once I have allowed that app by name. This is the whole of that
surface: what it is, how to call it, and what it will not do.

There are two ways in, for two different readers.

| You are | Use |
| --- | --- |
| An app on this phone | The content provider, below |
| An assistant that reads my cloud storage | The nightly summary file, at the bottom |

Nothing here goes over a network. Cashi Flow holds no INTERNET permission —
`AndroidManifest.xml` declares exactly one `uses-permission`, and it is for
on-device inference. A test fails if that ever stops being true.

---

## The content provider

### Authority

```
content://com.weberq.cashiflow.finances
```

### Both gates

An app has to get through two of them, and they are different on purpose.

**1. The Android permission.** Declare it, or you cannot even reach the
provider:

```xml
<uses-permission android:name="com.weberq.cashiflow.permission.READ_FINANCES" />
```

It is `protectionLevel="normal"`, so it is granted at install. That is the point
— it puts your intent on your own app's details page, where I can see it before
I ever open Cashi Flow.

**2. My say-so.** A permission granted at install, to an app I may have
installed for an unrelated reason, is the wrong shape for a ledger. So the
provider also checks a grant that starts shut, and the only place it can be
opened is **Cashi Flow → Settings → App access**.

Until it is open, every query that carries a figure throws:

```
SecurityException: Cashi Flow has not been given permission for
<your.package> to read <tool>. Open Cashi Flow, then Settings,
then App access to decide.
```

That failed call is recorded, so the request appears in App access as *"Asking
now"* and I can answer it. Nothing is queued to be served afterwards — once
allowed, you ask again.

If I refuse you, asking repeatedly will not put the question back in front of
me. You stay refused until I forget you by hand.

### What you can ask for

Every grant is per query. Being allowed one does not allow the rest.

| Path | Grants as | Query parameters |
| --- | --- | --- |
| `tools` | — *(no grant needed)* | — |
| `status` | — *(no grant needed)* | — |
| `account_balances` | `get_account_balances` | — |
| `monthly_expenses` | `get_monthly_expenses` | `month=2026-12` |
| `upcoming_emis` | `get_upcoming_emis` | `within_days=30` |
| `credit_card_dues` | `get_credit_card_dues` | — |
| `transactions` | `search_transactions` | `from`, `to`, `account_id`, `category_id`, `type`, `limit`, `offset` |

`tools` and `status` answer without a grant because neither carries a figure.
One is a catalogue, the other a timestamp — you need both to know what to ask
for and whether it is worth asking, before I have decided anything.

### What comes back

A one-row cursor:

| Column | |
| --- | --- |
| `tool` | which query answered |
| `as_of` | the instant the figures were true |
| `generated_at` | when the file was written |
| `age_seconds` | how old that is, now |
| `currency` | `INR` |
| `schema_version` | bump means the shape changed |
| `json` | the answer |

```kotlin
val uri = Uri.parse("content://com.weberq.cashiflow.finances/credit_card_dues")
contentResolver.query(uri, null, null, null, null)?.use { cursor ->
    if (!cursor.moveToFirst()) return
    val age = cursor.getLong(cursor.getColumnIndexOrThrow("age_seconds"))
    val body = JSONObject(cursor.getString(cursor.getColumnIndexOrThrow("json")))
    // body.totals.owed_on_cards, body.cards[], body.limit_pools[]
}
```

### How fresh it is, and why it is not live

The provider does not read the ledger. It reads a file the app wrote the last
time it was open.

That is deliberate, and it is the same call the daily backup makes. The ledger
is Hive, the Dart isolate already holds the lock on those boxes, and a second
reader on a binder thread is how a ledger gets corrupted. So the app works every
answer out while it is running, leaves them in a file, and the provider serves
that. One implementation of every figure, and it is the one on my screens.

The cost is honest and it is yours to handle: **check `age_seconds`.** Every
answer carries it. If it is large, the app has not been opened in a while.

### Two edges worth knowing

**`within_days` rounds outwards.** Each horizon — 7, 30, 90 — is a whole answer
computed in advance. Ask for 45 and you are served the 90-day answer. The body's
own `within_days` says which you got, so nothing is mislabelled. It never rounds
inwards: an answer that left out something due would be worse than one that
mentions something far off.

**`transactions` holds the most recent page only.** Up to 500 visible rows.
Filtering happens within that set, and the answer tells you where its edge is:

```json
"rows_held": 500, "source_total": 836, "truncated": true
```

`truncated: true` means there are older rows the file does not hold. Do not read
a short answer as a complete one.

### What it will not do

* **Write anything.** `insert`, `update` and `delete` throw
  `UnsupportedOperationException`. There is no write path to disable.
* **Hand your access on.** `grantUriPermissions="false"`. An app I allowed
  cannot pass the figures to one I never saw.
* **Carry a secret.** No API keys, no reference numbers, no raw notification
  text, no account holder name. Runs of six or more digits in free text are cut
  to their last four, emails and UPI handles are replaced, and anything longer
  than 120 characters is truncated — a note is a note, and anything longer is a
  pasted statement.

### Names of other people

Some of these figures are debts on cards I rotate for other people. Whether
those people are named is my choice, in App access.

With names withheld, the holder field reads `someone else 1`, `someone else 2`
and so on. The numbers are stable across every answer from the same ledger, so
carrying `someone else 4` from the card list to the dues total is correct. The
number says two rows are the same person and nothing else.

**It covers the holder field only.** Anything I typed myself goes out as I wrote
it — a card I named `Nithin Cycle`, a loan I named `Repaid Sriram`, a payment
titled `To Nithin`. Rewriting my own words would also rename `Kotak Mahindra
Bank`, so the app leaves them alone.

---

## The nightly summary, for an assistant that reads cloud storage

ChatGPT cannot use the provider above. Its custom MCP connectors are web-only
and need a public HTTPS URL, and nothing in its Android app looks for a content
provider on the same phone. So that reader is served a different way, and Cashi
Flow's part in it is small on purpose.

Under **Settings → Data management**, the daily backup writes to a folder I
choose. Alongside the Hive boxes it now leaves:

```
<chosen folder>/Cashi flow/cashi-flow-summary.json     ← newest, fixed name
<chosen folder>/Cashi flow/2026-12-29/cashi-flow-summary.json
```

The top-level copy is the one to point an assistant at. It is overwritten each
night and its name never changes, so a link to it does not go stale — a file
inside a dated folder would need re-pointing every day.

Cashi Flow does not upload it. It cannot: no INTERNET permission. Getting that
folder into cloud storage is a folder-sync app's job, or mine. Cashi Flow's
responsibility ends at writing the file.

The summary holds the same masked figures as the provider, in the readable
export shape: balances, what is owed, what is due, the months, the categories
and the recent transactions. It is **not a backup** — the `.hive` files next to
it are. Nothing can be restored from the summary.
