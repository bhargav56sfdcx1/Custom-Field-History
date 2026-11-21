# Breaking the 20‑Field Limit: Building Custom Field History in Salesforce

*A metadata‑driven, platform‑event‑powered field history framework you can drop into any org.*

---

## The problem

Salesforce's built‑in field history tracking is great — until you hit its ceiling:

- **20 fields per object.** That's the hard limit. On a heavily‑used `Account` or a compliance‑critical custom object, 20 fields disappears fast.
- **Only Create/Update.** No first‑class control over delete or undelete.
- **Retention limits.** Standard history is retained for ~18–24 months.
- **Setup Audit Trail is different.** It tracks *config* changes, not *data* changes.

If you work in a regulated industry (finance, healthcare, insurance), "we can only track 20 fields" is not an answer auditors love.

So let's build our own — one that tracks **any number of fields, on any object, for any operation**, without slowing down the transactions users care about.

---

## The design goals

1. **No limits.** Track as many fields as you want, on any object.
2. **Per‑operation control.** Choose Create / Update / Delete / Undelete independently, per field.
3. **Zero per‑object code.** Adding a new object should be configuration, not a rewrite.
4. **No performance tax.** History logging must not slow down (or roll back) the user's save.
5. **Best practices throughout.** Bulkified, governor‑friendly, testable.

---

## The architecture

Four moving parts:

1. **Custom Metadata (`Field_History_Config__mdt`)** — the single source of truth for *what* we track. Each record maps an **object + field** to four booleans (track on create/update/delete/undelete) and an `Active` switch.

2. **A generic capture service (`FieldHistoryService`)** — dropped into any object trigger via a single line. It reads the metadata, diffs old vs. new values, and publishes **one platform event for the whole trigger batch**, packing every record and its field changes into a compact JSON payload.

3. **A platform event (`Field_History_Event__e`)** — the decoupling layer. Publishing is cheap and happens *after commit*, so the tracked transaction stays fast and we only log changes that actually stuck. Emitting one event per transaction (rather than per record or per field) keeps event‑allocation usage tiny — updating 100 records fires a single event.

4. **A log object (`Custom_Field_History__c`)** — an immutable, OOB‑style table. A trigger on the platform event fans the JSON payload back out and bulk‑inserts one row per field change — across every record — in a single DML.

```
DML → Object Trigger → FieldHistoryService → Field_History_Event__e → FieldHistoryEventProcessor → Custom_Field_History__c
                              ▲
                    Field_History_Config__mdt
```

### Why platform events?

This is the key architectural decision. If we inserted history rows *inside* the user's transaction, we'd:

- Add DML rows and CPU to every save.
- Risk rolling back the user's change if history logging failed.

Instead, `FieldHistoryService` just calls `EventBus.publish(events)` — one bulk call. With **Publish After Commit** behavior, Salesforce delivers those events in a **separate transaction** only if the original DML committed. The history write is completely isolated from the source save. Fast, safe, and self‑healing.

---

## The code that matters

### 1. Configuration lives in metadata

```apex
public with sharing class FieldHistoryConfigProvider {
    public static ObjectHistoryConfig getObjectConfig(String objectApiName) {
        if (cache == null) cache = buildCache();
        return cache.get(objectApiName.toLowerCase());
    }
    // ...caches per‑object, per‑operation field sets for the whole transaction
}
```

### 2. One generic engine, bulkified

```apex
public static void captureChanges(
    TriggerOperation operation,
    List<SObject> newRecords,
    Map<Id, SObject> oldMap
) {
    String objectApiName = resolveObjectName(newRecords, oldMap);
    FieldHistoryConfigProvider.ObjectHistoryConfig cfg =
        FieldHistoryConfigProvider.getObjectConfig(objectApiName);
    if (cfg == null) return; // not configured → do nothing

    // Collect every changed record in the batch...
    List<FieldHistoryRecordChange> recordChanges = new List<FieldHistoryRecordChange>();
    for (SObject record : records) {
        List<FieldHistoryChange> changes = buildChanges(operation, record, oldMap, fields, fieldMap);
        if (!changes.isEmpty()) {
            recordChanges.add(new FieldHistoryRecordChange(record.Id, changes));
        }
    }
    // ...and emit ONE event for the whole batch (chunked only if it won't fit).
    publish(buildEvents(objectApiName, operationLabel, recordChanges));
}
```

Notice: **no SOQL or DML in loops**, describe results cached, only genuinely changed fields are captured, and the entire batch publishes as **one event** — 100 records updated fires a single event, not 100.

### 3. Plugging in an object is one line

```apex
trigger AccountFieldHistoryTrigger on Account
    (after insert, after update, after delete, after undelete) {
    FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
}
```

That's the entire integration for a new object. Everything else is metadata.

### 4. Persisting the log, bulkified with partial success

```apex
trigger FieldHistoryEventTrigger on Field_History_Event__e (after insert) {
    FieldHistoryEventProcessor.process(Trigger.new);
}
```

```apex
List<Database.SaveResult> results = Database.insert(logs, false); // one bad row can't block the batch
```

---

## The admin experience

Nobody should edit XML to add a tracked field. A Lightning Web Component (`fieldHistoryConfig`) gives admins a point‑and‑click UI:

- Pick an object → pick a field → toggle Create/Update/Delete/Undelete (all on by default).
- See everything currently tracked in an inline‑editable table.
- Hit **Save** — the component writes the custom metadata through the **Metadata API** (`Metadata.Operations.enqueueDeployment`), since CMDT can't be modified with standard DML.

---

## Testing it properly

Platform events need a little care in tests. Events published with *Publish After Commit* are delivered at `Test.stopTest()`:

```apex
Test.startTest();
insert new Account(Name = 'Acme', Phone = '111');
Test.stopTest(); // events fire here → trigger → Custom_Field_History__c rows exist

System.assertEquals(2, [SELECT COUNT() FROM Custom_Field_History__c WHERE Operation__c = 'Create']);
```

A `@TestVisible` config override lets the suite inject deterministic configuration without depending on deployed metadata, and a 200‑record test proves the whole pipeline is bulk‑safe.

---

## What you get

- **Unlimited** tracked fields, on **any** object.
- **Per‑operation** granularity.
- **No performance impact** on the tracked transaction.
- **Configuration, not code**, to onboard new objects.
- A clean, immutable `Custom_Field_History__c` you fully own.

The full source is on GitHub as an unmanaged package — clone it, deploy it, and start tracking everything.

*Built with Apex, Platform Events, Custom Metadata, and LWC. MIT licensed.*
