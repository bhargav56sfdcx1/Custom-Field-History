# Custom Field History for Salesforce

A metadata‑driven, platform‑event‑powered **custom field history** framework that removes Salesforce's built‑in field‑tracking limits.

> Salesforce lets you track history on a **maximum of 20 fields per object**. This framework lets you capture history on **any number of fields, on any object**, per DML operation, with zero per‑object Apex.

---

## Why this exists

| Standard Salesforce | Custom Field History |
|---|---|
| Max 20 tracked fields per object | Unlimited fields, any object |
| `Create` / `Update` only, no per‑op control | Per‑operation control: **Create / Update / Delete / Undelete** |
| History retained ~18–24 months | Stored in a custom object you own & control |
| Config via page layout, per object | Central **custom metadata** + point‑and‑click LWC |
| Adds to the tracked transaction | **Asynchronous** via Platform Events — no impact on the source transaction |

---

## Architecture

```
        DML on any object (Account, Contact, MyObject__c ...)
                              │
                    after insert/update/delete/undelete
                              │
                 ┌────────────▼─────────────┐
                 │      Object Trigger        │  (1 line: forwards trigger context)
                 └────────────┬─────────────┘
                              │
                 ┌────────────▼─────────────┐        reads
                 │    FieldHistoryService     │◄──────────────  Field_History_Config__mdt
                 │  (generic capture engine)  │   (what to track, per operation)
                 └────────────┬─────────────┘
                              │ EventBus.publish — ONE event per record (bulk)
                 ┌────────────▼─────────────┐
                 │    Field_History_Event__e  │  Platform Event (PublishAfterCommit)
                 │  + Changes__c JSON payload │  all field changes for the record
                 └────────────┬─────────────┘
                              │ after insert
                 ┌────────────▼─────────────┐
                 │  FieldHistoryEventProcessor│  fan JSON → rows, single bulk insert
                 └────────────┬─────────────┘
                              │
                 ┌────────────▼─────────────┐
                 │    Custom_Field_History__c │  Immutable log (OOB‑style table)
                 └───────────────────────────┘
```

**Why platform events?** The tracked transaction only pays for a bulk `EventBus.publish`. Writing the history rows happens in a **separate transaction**, so history logging never slows down (or rolls back) the user's save. `PublishAfterCommit` guarantees we only log changes that actually committed.

---

## Components

### Data model
| Component | API Name | Purpose |
|---|---|---|
| Custom Metadata Type | `Field_History_Config__mdt` | Declares which **object + field** is tracked, and for which **operations** (`Track_On_Create/Update/Delete/Undelete__c`) plus an `Active__c` switch. |
| Platform Event | `Field_History_Event__e` | Carries **one record's** full set of tracked changes: record-level metadata (object, record id, operation, user, timestamp, transaction id) plus all field changes as a compact JSON payload in `Changes__c`. |
| Custom Object | `Custom_Field_History__c` | The persistent, immutable field‑history log. One row per changed field per operation, modeled after the OOB field‑history table. |

### Apex
| Class | Responsibility |
|---|---|
| `FieldHistoryConfigProvider` | Cached accessor over the custom metadata (per‑object, per‑operation field sets). `@TestVisible` override for deterministic tests. |
| `FieldHistoryService` | **Generic, bulk‑safe** capture engine. `captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap)`. Diffs old vs new and publishes **one event per changed record**. |
| `FieldHistoryEventProcessor` | Fans each event's JSON payload back out into `Custom_Field_History__c` rows across all events in a **single bulk DML** (partial‑success). |
| `FieldHistoryChange` | Compact serializable DTO for one field change (`f`/`o`/`n`), used as the event's JSON payload. |
| `FieldHistoryConfigController` | LWC controller: list trackable objects/fields, read existing config, and save config via the Metadata API. |
| `FieldHistoryMetadataDeployCallback` | Async callback for the CMDT metadata deployment. |
| `FieldHistoryException` | Framework exception. |

### Triggers
| Trigger | Notes |
|---|---|
| `FieldHistoryEventTrigger` (on `Field_History_Event__e`) | Thin — delegates to `FieldHistoryEventProcessor`. |
| `AccountFieldHistoryTrigger` (on `Account`) | **Sample** showing the one‑line integration. Copy it for any object you want to track. |

### UI
- **`fieldHistoryConfig` LWC** + **Field History Configuration** tab: pick an object, pick a field, choose operations (all selected by default), and save. Existing config is shown in an inline‑editable table.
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
- **One event per record** — the number of published events scales with records changed, not fields changed, minimizing event‑allocation usage. Each event's field detail travels as a JSON payload the processor fans back out.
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
