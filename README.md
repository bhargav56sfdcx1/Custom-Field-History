# Custom Field History

Salesforce field history stops at 20 fields per object, tracks only create and update, and keeps that history for about 18–24 months. This project records **any number of fields, on any object, for create, update, delete, and undelete**, without making the user's save wait for the audit write.

## The problem

Standard field history is written during the save itself.

| Standard field history | What that means in practice |
|---|---|
| 20 fields per object | A busy object cannot track every field that matters. |
| Create and update only | Deletes and undeletes leave no field-level trail. |
| Kept about 18–24 months | Older audit data disappears. |
| Written in the same transaction | Every extra tracked field adds work to the user's save. |
| Configured per object | There is no single place to see, or pause, tracking. |

## The solution

An admin chooses the object, the fields, and the operations on one Lightning page. That choice is stored as custom metadata. Each object gets a trigger that is a single line. From there the platform does four jobs:

1. **Decide.** On save, `FieldHistoryService` reads the metadata and keeps only the fields configured for that operation. An object-level switch can pause tracking without deleting the field list.
2. **Hand off.** The service publishes **one platform event for the whole save**, and only **after the save commits**. If the save rolls back, nothing is logged. One hundred records still produce one event.
3. **Record.** A separate transaction expands that event into one `Custom_Field_History__c` row per changed field. A row that fails is written to a failure log; the rest of the batch still saves.
4. **Keep.** A scheduled batch copies older rows into a Big Object and deletes them from the custom object only after the copy succeeds. Recent history stays easy to query. Older history stops using standard data storage.

The save the user just made pays for one event publish. The audit rows are written afterward.

## Architecture

```mermaid
sequenceDiagram
    actor User
    participant Save as Record save
    participant Svc as FieldHistoryService
    participant Cfg as Field History Config
    participant Evt as Platform event
    participant Proc as Event processor
    participant Log as Custom Field History
    participant Arc as Big Object archive

    User->>Save: Create, update, delete, or undelete
    Save->>Svc: One-line object trigger
    Svc->>Cfg: Which fields apply to this operation?
    Svc->>Evt: One event, published after commit
    Note over Save,Evt: The user transaction ends here
    Evt->>Proc: Separate transaction
    Proc->>Log: One row per changed field
    Log->>Arc: Scheduled batch copies rows, then deletes them
```

| Piece | What it is | Why it is there |
|---|---|---|
| Field History Config | Custom metadata | Which object, which fields, and which operations. One switch pauses a whole object. |
| Object trigger | One line of Apex per object | Passes the save to the shared service. |
| Platform event | `Field_History_Event__e` | Carries the whole batch as one JSON payload, and only after the save commits. |
| Custom Field History | Custom object | The recent audit log. One row per field change. This is what the Lightning pages read. |
| Failure log | `Field_History_Log__c` | A payload that could not be read, or a history row that failed to insert. |
| Big Object archive | `Custom_Field_History_Archive__b` | Long-term copy. Filled by `FieldHistoryArchiveBatch`. |
| Lightning pages | Config, explorer, and record history | Admins choose what to track and read recent history. |

A field change is stored as its own row: object, record, field, old value, new value, operation, who changed it, and when. The same shape is copied into the archive.

---

## Reference

### Data model
| Component | API Name | Purpose |
|---|---|---|
| Custom Metadata Type | `Field_History_Config__mdt` | Declares which **object + field** is tracked, and for which **operations** (`Track_On_Create/Update/Delete/Undelete__c`) plus an `Active__c` switch. An object-level **sentinel** row (`Field_API_Name__c = *`) carries `Object_Enabled__c` — set to `false` to stop all tracking for that object without deleting field configs. |
| Platform Event | `Field_History_Event__e` | Carries **the whole trigger batch**: transaction-level metadata (object, operation, user, timestamp, transaction id) plus every record and its field changes as a compact JSON payload in `Changes__c`. One event per transaction (chunked only if the payload would exceed the field limit). |
| Custom Object | `Custom_Field_History__c` | The recent, queryable audit log. One row per changed field per operation. |
| Custom Object | `Field_History_Log__c` | Failure log for a payload that could not be parsed or a history row that failed to insert. |
| Big Object | `Custom_Field_History_Archive__b` | Long-term copy of the audit log, stored outside standard data storage. |

### Apex
| Class | Responsibility |
|---|---|
| `FieldHistoryConfigProvider` | Cached accessor over the custom metadata (per‑object, per‑operation field sets). Honors the object sentinel kill switch (`Object_Enabled__c`). `@TestVisible` override for deterministic tests. |
| `FieldHistoryService` | **Generic, bulk‑safe** capture engine. `captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap)`. Diffs old vs new and publishes **one event for the entire batch** (100 records → 1 event). |
| `FieldHistoryEventProcessor` | Fans each event's JSON payload (all records × all fields) back out into `Custom_Field_History__c` rows in a **single bulk DML** (partial‑success). Failures go to `Field_History_Log__c`. |
| `FieldHistoryArchiveBatch` | Copies audit rows into the Big Object, then hard-deletes only the rows that archived successfully. Runnable as a batch or on a schedule. |
| `CustomFieldHistoryController` | Read API for the history Lightning pages. Keyset pagination, one page at a time. |
| `FieldHistoryRecordChange` / `FieldHistoryChange` | Compact serializable DTOs — a record (`r`) with its field changes (`c`), each change being `f`/`o`/`n`. Together they form the event's JSON payload. |
| `FieldHistoryConfigController` | LWC controller: list trackable objects/fields, read existing config, and save config via the Metadata API. |
| `FieldHistoryMetadataDeployCallback` | Async callback for the CMDT metadata deployment. |
| `FieldHistoryException` | Framework exception. |

### Triggers
| Trigger | Notes |
|---|---|
| `FieldHistoryEventTrigger` (on `Field_History_Event__e`) | Thin — delegates to `FieldHistoryEventProcessor`. |
| `AccountFieldHistoryTrigger` (on `Account`) | **Sample** showing the one‑line integration. Copy it for any object you want to track. |

### UI
- **`fieldHistoryConfig` LWC** + **Field History Configuration** tab: pick an object, toggle **object-level tracking** on/off, pick a field, choose operations (all selected by default), and save. Existing field config is shown in an inline‑editable table.
- **`fieldHistoryExplorer` LWC**: org-wide recent history, filterable by object, user, and date.
- **`recordFieldHistory` LWC**: history for the record on the page.
- **Custom Field History** Lightning app bundling the config tab and the Custom Field History log tab.
- **Custom Field History Admin** permission set.

---

## Add a new object to field history

1. **Configure** the field(s): open the *Field History Configuration* tab → select the object & field → choose operations → **Save**. (This deploys `Field_History_Config__mdt` records via the Metadata API — allow ~1 minute.)
2. **Create the trigger** (one time per object) — copy the sample:

```apex
trigger ContactFieldHistoryTrigger on Contact (after insert, after update, after delete, after undelete) {
    FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
}
```

That's it — no other code changes. The service reads the metadata and captures exactly what you configured.

> Tip: If you use a trigger framework/handler, just call `FieldHistoryService.captureChanges(...)` from your after‑event handler method instead of a raw trigger.

---

## Deploy

```bash
# Authorize your org
sf org login web --alias myorg

# Deploy everything
sf project deploy start --source-dir force-app --target-org myorg

# Assign the permission set
sf org assign permset --name Custom_Field_History_Admin --target-org myorg

# Run the tests
sf apex run test --target-org myorg --code-coverage --result-format human
```

Then add the sample `Field_History_Config__mdt` records (Account Name / Phone ship with the repo) or configure your own from the LWC.

---

## Design decisions & best practices

- **Bulkified everywhere** — no SOQL/DML inside loops; all events published in one bulk call and all history rows inserted in one bulk DML.
- **One event per transaction** — a 100‑record update publishes a single event (not 100), minimizing event‑allocation usage. The batch's full detail travels as a JSON payload the processor fans back out; it only splits into multiple events if the payload would exceed the `Changes__c` field limit.
- **Metadata‑driven** — behavior changes are configuration, not code.
- **Async by design** — platform events keep the tracked transaction fast and isolated.
- **Governor‑friendly** — describe results and metadata are cached for the transaction.
- **Partial success** — a single bad log row never blocks the batch (`Database.insert(list, false)`).
- **Safe field access** — configured fields are validated against the object's describe before `get()`.
- **Test‑friendly** — `@TestVisible` config override makes the suite deterministic and independent of deployed CMDT.

## Limitations / notes

- Editing custom metadata from the LWC uses the **Metadata API** (asynchronous). The list refreshes a few seconds after save; large changes may take up to a minute.
- Platform events count against your org's **event publishing allocations**.
- Old/new values are stored as text (long text area, 131,072 chars). Blob fields are summarized.

---

## License

MIT — see [`LICENSE`](LICENSE). Free to use, fork, and ship as an unmanaged package.
