# Custom Field History

This tool keeps a readable log of field changes on Salesforce records. It covers more fields than Salesforce’s built-in history, and it includes deletes and restores.

**Product owners and scrum masters** can stop at [Technical details](#technical-details). The first half is the problem, the outcome, the screens, and the rules an admin follows.

**Salesforce architects and leads** should read the first half for the outcome, then [Technical details](#technical-details) for the objects, the message design, the deploy, and the rules the code enforces.

## The problem

Salesforce already has field history. It is not enough for a team that needs a full trail.

<table>
  <thead>
    <tr>
      <th>What Salesforce history does</th>
      <th>What that means for the business</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>20 fields per object</td>
      <td>A busy object cannot track every field that matters.</td>
    </tr>
    <tr>
      <td>New records and edits only</td>
      <td>A deleted record, or a record brought back from the recycle bin, has no field-level trail.</td>
    </tr>
    <tr>
      <td>Kept for about 18–24 months</td>
      <td>Older history disappears.</td>
    </tr>
    <tr>
      <td>Written while the user is still waiting for the save</td>
      <td>Tracking more fields makes the save slower. A failure in the log can fail the save the user wanted.</td>
    </tr>
    <tr>
      <td>Set up object by object</td>
      <td>There is no single page to see what is tracked, pause an object, or read history across objects.</td>
    </tr>
  </tbody>
</table>

Teams then either stop tracking fields they care about, or they ask for a custom trigger on every object. Those triggers usually write the log during the save, so the person on the screen waits, and a logging error can block the real work.

## How the tool works

An admin chooses the object, the fields, and which actions to record: create, update, delete, and undelete. That choice lives in configuration, not in a new piece of code for each field.

When someone saves a record, four things happen.

1. **Decide.** The save looks at the configuration and keeps only the fields that admin turned on for that action. An object can be paused without deleting the field list.
2. **Hand off.** The save sends one message that describes the whole save. The person’s screen finishes as soon as their record is saved. If the save is cancelled, no message is sent and nothing is logged.
3. **Record.** A separate step turns that message into one history line per changed field: what it was, what it is, who changed it, and when. One bad line is stored in a failure log. The other lines still save.
4. **Keep.** A nightly job moves older lines into long-term storage, then removes them from the recent log only after the copy succeeds. Recent history stays easy to search. Older history stops using the storage the org pays for on normal records. The default is to move lines older than 7 days. The job runs at 2:00 in the morning.

![A record save becomes one message, then recent history lines, then long-term storage](docs/images/how-it-works.svg)

Each history line answers the same questions: which object, which record, which field, the old value, the new value, the action, who did it, and when. The long-term copy keeps that same shape.

What people notice day to day:

- The record save feels like a normal save.
- The history line appears a moment later, not inside the save spinner.
- A cancelled or failed save leaves no history line.
- Changing what is tracked does not require a new project for each field. It does require a one-time hook on each new object. That hook is described for the delivery team under [What has to be true before history is captured](#what-has-to-be-true-before-history-is-captured).

## Why the log is written after the save

The log is a message sent at the end of a successful save, not extra work inside the save.

A background job was the other option. A job would also run after the save, but every Account and Contact save would wait in the same queue as the rest of the org’s background work. A message stays on its own path. If Salesforce delivers the same message twice, the second copy is ignored, so the log is not duplicated.

The comparison an architect needs, including limits and failure handling, is in [Platform event instead of a Queueable](#platform-event-instead-of-a-queueable).

## What has to be true before history is captured

Installing the package does not start logging a new object by itself. These are the business steps. The exact commands and the code snippet are in [Deploy and connect a new object](#deploy-and-connect-a-new-object).

1. A developer deploys the package and gives admins the **Custom Field History Admin** permission.
2. Account, Contact, and New Custom Object are already connected. Any other object needs a one-time connection, a few lines a developer adds once.
3. Standard objects such as Lead or Opportunity appear in the picker only when the package is told to offer them. Account, Contact, Lead, Opportunity, Case, and Task are already offered. Custom objects appear on their own.
4. An admin opens **Field History Configuration**, adds at least one field, leaves the object switched on, and clicks **Save configuration**.
5. The note under that button is the expectation to set with the team: **the change is saved after deployment**, which can take up to a minute. History for that field starts after the deployment finishes, not the instant the button is clicked.
6. People read the result in the apps below. On any other record page, an admin can add the component named **Record History**.

The nightly archive is optional. Without it, history stays in the recent log and uses normal storage. With it, lines older than the retention window move to long-term storage.

## Where to look

Two apps hold the new screens. Use them on a desktop browser.

<table>
  <thead>
    <tr>
      <th>App</th>
      <th>Open it when you want to</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>Custom Field History</td>
      <td>Set up tracking, then read history</td>
    </tr>
    <tr>
      <td>Field History Explorer</td>
      <td>Read history first. Setup is still on the app</td>
    </tr>
  </tbody>
</table>

<table>
  <thead>
    <tr>
      <th>Screen</th>
      <th>What a person does there</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>Field History Configuration</td>
      <td>Choose fields. Each row shows Active or Inactive. Edit and delete are icons.</td>
    </tr>
    <tr>
      <td>Field History Explorer</td>
      <td>Search recent history. A second tab on the same page shows the long-term archive.</td>
    </tr>
    <tr>
      <td>Field History</td>
      <td>The same recent history, on its own tab.</td>
    </tr>
    <tr>
      <td>Field History Archive</td>
      <td>Search the long-term copy.</td>
    </tr>
    <tr>
      <td>Record page, History tab</td>
      <td>One record’s story from three places: Salesforce’s own history, this tool’s recent log, and the archive.</td>
    </tr>
  </tbody>
</table>

In the current org:

- [Field History Configuration](https://orgfarm-1dc41ccba2-dev-ed.develop.lightning.force.com/lightning/n/Custom_Field_History_Config)
- [Field History Explorer](https://orgfarm-1dc41ccba2-dev-ed.develop.lightning.force.com/lightning/n/Field_History_Explorer)
- [Field History](https://orgfarm-1dc41ccba2-dev-ed.develop.lightning.force.com/lightning/n/Field_History_List)
- [Field History Archive](https://orgfarm-1dc41ccba2-dev-ed.develop.lightning.force.com/lightning/n/Field_History_Archive)

The History tab on Account, Contact, and New Custom Object appears when the record is opened from one of these two apps. Opening the same Account from the Sales app still uses that app’s own page. In App Builder the piece to drop on a page is named **Record History**, and it can go on any record page.

![Configuration screen: pick a field, see Active or Inactive, edit or delete, then save](docs/images/screen-config.svg)

![Explorer: recent history and an Archive tab, with filters for object, action, person, and dates](docs/images/screen-explorer.svg)

![A record’s History tab: Salesforce history, this tool’s log, and the archive, together](docs/images/screen-record.svg)

## Rules for what gets tracked

Two kinds of rules matter in planning and in UAT.

**Choices someone makes** are written down on purpose: which object, which field, which actions, and whether tracking is on.

**Rules the tool applies on its own** fill in the gaps, and they block fields that would not make a useful or safe log.

![Choices an admin sets, and rules the tool applies on its own](docs/images/config-rules.svg)

### Choices someone makes

- A standard object is offered in the picker only when someone has included it. Account, Contact, Lead, Opportunity, Case, and Task are included with the package. A custom object does not need that step.
- An exclude entry hides an object that would otherwise appear.
- Each field row records the object, the field, the four actions (create, update, delete, undelete), and Active or Inactive.
- Edit can change the actions and Active. It cannot change which object or field the row is about. Delete asks for confirmation, then removes that setup row.
- An object-level switch pauses every field on that object and leaves the field list in place, so it can be turned back on later.
- The same switch is where an admin allows that object to be copied into long-term storage.
- A field Salesforce is already tracking in its own history cannot also be Active here. The row can be set to Inactive so it can be removed. The point is one trail per field, not two copies.
- If the object switch is on, save requires at least one Active field. A paused object can be saved with none.

### Rules the tool applies on its own

- A new field is saved with all four actions selected, and as Active, unless the admin clears them.
- An object with no pause switch is treated as on. Lines are still written only for Active fields.
- Long text, rich text, and system fields (such as Id, Created Date, and Last Modified Date) are not offered. They change on their own or are too large for the message.
- Custom settings, objects nobody can edit, and Salesforce’s own history, feed, and share tables are not offered.
- A field that is configured and Active still produces nothing until that object has the one-time connection described above.
- After **Save configuration**, the screen updates immediately, and the real setup is stored when the deployment finishes.

## About me

I built this package for Salesforce orgs that have outgrown standard field history. I wanted a trail an admin can turn on per field, that still records a delete and a restore, and that does not make the person saving the record wait for the log. The screens in the first half, and the design in the technical section, are that tool.

The license is MIT. See [LICENSE](LICENSE).

---

## Technical details

This section is for Salesforce architects and leads. Names below are the API names in the repository.

### Runtime path

`FieldHistoryService.captureChanges` is the only call an object trigger makes. It reads `Field_History_Config__mdt` through `FieldHistoryConfigProvider` (cached for the transaction), diffs old and new for the fields configured on that operation, and publishes **one** `Field_History_Event__e` for the trigger batch. A batch of 100 records is still one event. The batch is split only when the JSON in `Changes__c` would pass about 120,000 characters, under the 131,072 long-text limit.

`EventBus.publish` delivers only after the user transaction commits. A rollback publishes nothing.

`FieldHistoryEventTrigger` delegates to `FieldHistoryEventProcessor`, which fans the JSON out to one `Custom_Field_History__c` row per field change in a single partial-success insert. Parse failures and row failures go to `Field_History_Log__c`. The first delivery stores `EventUuid` on `Field_History_Event_Receipt__c`. A later bus duplicate has the same `EventUuid` and a new ReplayId, and is skipped. Archive deletes history rows. The receipt stays, so a replay after archive still does not insert a second set.

```mermaid
sequenceDiagram
    actor User
    participant Save as Record save
    participant Svc as FieldHistoryService
    participant Cfg as Field_History_Config__mdt
    participant Evt as Field_History_Event__e
    participant Proc as FieldHistoryEventProcessor
    participant Log as Custom_Field_History__c
    participant Arc as Custom_Field_History_Archive__b

    User->>Save: Create, update, delete, or undelete
    Save->>Svc: One-line object trigger
    Svc->>Cfg: Fields for this operation
    Svc->>Evt: One event after commit
    Note over Save,Evt: User transaction ends
    Evt->>Proc: Separate transaction
    Proc->>Log: One row per changed field
    Log->>Arc: FieldHistoryArchiveBatch copies, then deletes
```

The event subscriber runs as Automated Process. `Changed_By__c` is copied onto the event in the triggering transaction so the history row still names the user who saved.

### Platform event instead of a Queueable

Both leave the insert outside the user transaction, and both are discarded if that transaction rolls back. The event is the pipe this design uses because the old value must be snapshotted in the trigger, a redelivery must be idempotent, and the volume must stay off the async Apex flex queue.

![Platform event path compared with a Queueable](docs/images/event-vs-queueable.svg)

<table>
  <thead>
    <tr>
      <th></th>
      <th>Platform event</th>
      <th>Queueable</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>Work in the user transaction</td>
      <td>Build one JSON payload and publish it</td>
      <td>Enqueue one job and put old and new values in its state</td>
    </tr>
    <tr>
      <td>When it runs</td>
      <td>After commit, in the event trigger</td>
      <td>After commit, as async Apex</td>
    </tr>
    <tr>
      <td>Limit it spends</td>
      <td>Event publishing allocation</td>
      <td>Flex queue and the daily async Apex limit, shared with batch, schedulable, future, and every other Queueable</td>
    </tr>
    <tr>
      <td>If it runs twice</td>
      <td>Same <code>EventUuid</code> is ignored via the receipt</td>
      <td>A retry runs the whole job. A partial insert can duplicate rows unless the same receipt is built</td>
    </tr>
    <tr>
      <td>If processing is down</td>
      <td>Standard-volume events can be replayed for about 24 hours</td>
      <td>A job that exhausts retries is gone unless the payload was stored elsewhere</td>
    </tr>
    <tr>
      <td>Who it runs as</td>
      <td>Automated Process. The user is <code>Changed_By__c</code> on the event</td>
      <td>The user who enqueued it</td>
    </tr>
    <tr>
      <td>Payload</td>
      <td><code>Changes__c</code>. Split only past ~120,000 characters</td>
      <td>Heap and serializable job state. A later re-query cannot recover the old value</td>
    </tr>
  </tbody>
</table>

A Queueable would still be one job per batch and would still have its own governor limits. It would also place every tracked save behind the org’s other async work.

### Data model

<table>
  <thead>
    <tr>
      <th>Component</th>
      <th>API name</th>
      <th>Role</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td>Custom metadata</td>
      <td><code>Field_History_Config__mdt</code></td>
      <td>Object, field, the four <code>Track_On_*__c</code> flags, and <code>Active__c</code>. A sentinel row with <code>Field_API_Name__c = *</code> carries <code>Object_Enabled__c</code> and <code>Archive_Enabled__c</code>.</td>
    </tr>
    <tr>
      <td>Custom metadata</td>
      <td><code>Field_History_Object__mdt</code></td>
      <td>Include or Exclude, so the picker knows which standard objects to offer.</td>
    </tr>
    <tr>
      <td>Platform event</td>
      <td><code>Field_History_Event__e</code></td>
      <td>One message per batch: object, operation, user, timestamp, transaction id, and the compact JSON of every record’s field changes.</td>
    </tr>
    <tr>
      <td>Custom object</td>
      <td><code>Custom_Field_History__c</code></td>
      <td>Recent, queryable log. One row per changed field. This is what the Lightning pages read.</td>
    </tr>
    <tr>
      <td>Custom object</td>
      <td><code>Field_History_Log__c</code></td>
      <td>A payload that could not be parsed, or a history row that failed to insert. The failed payload is kept so it can be inspected.</td>
    </tr>
    <tr>
      <td>Custom object</td>
      <td><code>Field_History_Event_Receipt__c</code></td>
      <td>One row per <code>EventUuid</code> already handled.</td>
    </tr>
    <tr>
      <td>Big object</td>
      <td><code>Custom_Field_History_Archive__b</code></td>
      <td>Long-term copy. Index is <code>Object_Name__c</code>, <code>Record_Id__c</code>, <code>Change_Timestamp__c</code> DESC, <code>Field_Name__c</code>. No <code>COUNT()</code>, <code>OFFSET</code>, or filter on a non-index field. Operation and user are filtered in Apex. Scan caps are 200 on the archive list and 500 on the record view.</td>
    </tr>
  </tbody>
</table>

`FieldHistoryRecordChange` / `FieldHistoryChange` are the compact DTOs in the JSON: a record (`r`) and its changes (`c`), each change `f` / `o` / `n`.

### Apex map

<table>
  <thead>
    <tr>
      <th>Class</th>
      <th>Responsibility</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td><code>FieldHistoryConfigProvider</code></td>
      <td>Cached metadata. Honors the sentinel kill switch. <code>Object_Enabled__c = false</code> disables the object. A missing sentinel leaves it enabled.</td>
    </tr>
    <tr>
      <td><code>FieldHistoryService</code></td>
      <td><code>captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap)</code>.</td>
    </tr>
    <tr>
      <td><code>FieldHistoryEventProcessor</code></td>
      <td>JSON to history rows, partial success, receipt for duplicates.</td>
    </tr>
    <tr>
      <td><code>FieldHistoryArchiveBatch</code></td>
      <td>Copies into the big object with <code>Database.insertImmediate</code>, then hard-deletes only the source rows that archived. Schedulable. Default retention 7 days. <code>0</code> archives rows already saved, including today.</td>
    </tr>
    <tr>
      <td><code>FieldHistoryArchiveRunner</code></td>
      <td>Starts that batch on demand.</td>
    </tr>
    <tr>
      <td><code>FieldHistoryConfigController</code></td>
      <td>LWC read and save. Save uses the Metadata API deploy container. Delete uses a SOAP <code>deleteMetadata</code> callout because the deploy container cannot delete custom metadata.</td>
    </tr>
    <tr>
      <td><code>FieldHistoryMetadataDeployCallback</code></td>
      <td>Logs the async deploy result.</td>
    </tr>
    <tr>
      <td><code>CustomFieldHistoryController</code></td>
      <td>Recent-history pages. Keyset pagination. Operation is a SOQL filter.</td>
    </tr>
    <tr>
      <td><code>FieldHistoryArchiveListController</code></td>
      <td>Archive pages. Operation is filtered in Apex.</td>
    </tr>
    <tr>
      <td><code>RecordHistoryUnifiedController</code></td>
      <td>One record, three sources. Standard history object name is derived (<code>Account</code> → <code>AccountHistory</code>, <code>Foo__c</code> → <code>Foo__History</code>). Parent id field comes from describe.</td>
    </tr>
    <tr>
      <td><code>FieldHistorySampleData</code></td>
      <td>Inserts 3 Accounts and 5 Contacts each, then edits whatever the metadata currently audits.</td>
    </tr>
  </tbody>
</table>

### Deploy and connect a new object

Source API 62.0.

```bash
sf org login web --alias myorg
sf project deploy start --source-dir force-app --target-org myorg
sf org assign permset --name Custom_Field_History_Admin --target-org myorg
sf apex run test --target-org myorg --code-coverage --result-format human
```

The deploy includes the remote site `Field_History_Metadata`. Delete from the config page calls `URL.getOrgDomainUrl()/services/Soap/m/62.0` with a session from the Visualforce page `FieldHistoryApiSession` (`{!$Api.Session_ID}`). `UserInfo.getSessionId()` from Lightning is rejected with `INVALID_SESSION_ID`.

Leave the CronTrigger **Field History Archive** (`0 0 2 * * ?`) in place. A deploy that includes `FieldHistoryArchiveBatch` fails while that job is waiting. Abort and reschedule only when that class itself must be deployed.

Account, Contact, and `New_Custom_Object__c` already have the trigger. For another object:

```apex
trigger ContactFieldHistoryTrigger on Contact (after insert, after update, after delete, after undelete) {
    FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
}
```

From a trigger framework, call that same method from the four after-handlers. Which fields are captured is still only `Field_History_Config__mdt`.

Schedule once if the job is missing:

```apex
System.schedule('Field History Archive', '0 0 2 * * ?', new FieldHistoryArchiveBatch());
```

`FieldHistoryArchiveRunner.run()` uses the saved retention, or 7 days. `run(0)` archives every row already saved. `FieldHistorySampleData.generate()` builds a labeled Account and Contact set for the fields currently configured.

Record pages `Account_Record_Page`, `Contact_Record_Page`, and `New_Custom_Object_Record_Page` are assigned as View overrides on the two custom apps only, Large form factor. The component `recordHistoryUnified` (palette label **Record History**) is exposed on every record page with no object allow-list.

### Configuration rules the code enforces

`FieldHistoryConfigController` is the authority. The picture in the first half matches these rules.

**Explicit**

- `Field_History_Object__mdt` Action = Include is required before a standard object appears. Custom objects are listed without one. Action = Exclude removes an object either way.
- Field rows store object, field, the four track flags, and `Active__c`. Edit does not change object or field. Save deploys the full payload, including sentinels.
- Sentinel `Field_API_Name__c = *` with `Object_Enabled__c = false` is the kill switch. `Archive_Enabled__c` on that row gates the archive batch. `Archive_Job` is a reserved object name for the archive job row, not a tracked object.
- `toMetadataRecord` and `validateNotAlreadyInStandardHistory` reject an **active** row whose field has `FieldDefinition.IsFieldHistoryTracked`. An inactive row is allowed so it can be removed. Describe `isHistoryTracked()` is not available when this code compiles at API 62, so the check is that SOQL query.
- `validateEnabledObjectsHaveAField` rejects an enabled object with no active field. A stopped object may have none.
- `deleteConfig` validates the developer name against `[A-Za-z][A-Za-z0-9_]{0,39}` and deletes `Field_History_Config.<DeveloperName>`. A row with a blank developer name was never saved. The LWC removes it locally.
- The LWC does not `refreshApex` immediately after a modal save. The deploy is async, and a refresh would paint the old metadata over the table. The page tells the user the change is saved after deployment.

**Implicit**

- `boolOrTrue`: a null track flag or Active value is stored as true. At runtime a field is in an operation set only when that checkbox is true.
- `isObjectEnabled` is false only for an explicit sentinel of false. No sentinel means enabled. `getObjectConfig` still returns null when there is no active field row.
- Not offered, and rejected again on save: `TEXTAREA`, system fields (`Id`, `IsDeleted`, `CreatedById`, `CreatedDate`, `LastModifiedById`, `LastModifiedDate`, `SystemModstamp`, `LastReferencedDate`, `LastViewedDate`), and the sentinel name `*` used as a field.
- Picker skips objects that are inaccessible, not queryable, neither createable nor updateable, custom settings, or names ending in `__mdt`, `__e`, `__x`, `__history`, `__share`, `__feed`, `__tag`, `__changeevent`, `__b`.
- DeveloperName for a new row is derived from object and field, trimmed to 40 characters. Master label is trimmed to 40.

### Limits worth designing around

- Platform event delivery allocation, and about a 24-hour replay window for a standard-volume event.
- Old and new values are stored as text. Blob fields are summarized.
- Big-object queries cannot filter `Operation__c` or the user in SOQL. Both filters run in Apex after the index query.
- Standard history has no delete or undelete. The unified record view maps `Field = created` to Create and anything else from that object to Update.
- The config UI’s object and field lists use `Schema.getGlobalDescribe()`, which is slow on a large org. That cost is on the setup page, not on the record save.
