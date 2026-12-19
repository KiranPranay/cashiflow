## 0.1.0

* First version of Card Ledger as a Flutter module, ported from the web app.
* Overview (payment summary, dues board, owed-to-me, month spending,
  12-month trend, category and card breakdowns, statement coverage),
  Transactions (search, filters, add/edit/delete with undo), Cards (limits,
  fee waiver, cashback cap, statements), Settings (backup, restore, CSV,
  paste import, categories, people & receipts, sample data, erase).
* Reads and writes the web app's backup format (schema 3) without losing
  fields it does not use.
