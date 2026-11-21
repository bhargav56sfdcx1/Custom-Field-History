/**
 * Moves Custom_Field_History__c audit rows into the Custom_Field_History_Archive__b
 * Big Object and then hard-deletes the originals, so audit data no longer consumes
 * standard (billable) data storage while remaining fully retained in the archive.
 *
 * The archive mirrors the Custom Field History structure and adds
 * Original_Created_Date__c to preserve the CreatedDate of each source row.
 *
 * Usage:
 *   // Archive everything:
 *   Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
 *
 *   // Archive only rows older than 90 days (keep recent audit in the custom object):
 *   Database.executeBatch(new FieldHistoryArchiveBatch(90), 200);
 *
 *   // Schedule nightly (archives rows older than 90 days):
 *   System.schedule('Field History Archive',
 *       '0 0 2 * * ?', new FieldHistoryArchiveBatch(90));
 *
 * Notes:
 *   - Big Object rows are written with Database.insertImmediate. Only source rows
 *     whose archive write succeeds are deleted, so a partial failure never loses data.
 *   - The Big Object index (Object_Name__c, Record_Id__c, Change_Timestamp__c,
 *     Field_Name__c) is the composite primary key; it includes Field_Name__c so that
 *     every field change from a single transaction is preserved as its own row.
 *     Index budget is 100 characters: the DateTime counts as 3, so the text
 *     fields are 40 + 18 + 39.
 */
public with sharing class FieldHistoryArchiveBatch
    implements Database.Batchable<SObject>, Database.Stateful, Schedulable {

    /** When set (> 0) only rows whose CreatedDate is older than this many days are archived. */
    @TestVisible
    private Integer retentionDays;

    @TestVisible
    private Integer archivedCount = 0;
    @TestVisible
    private Integer failedCount = 0;

    public FieldHistoryArchiveBatch() {
        this(null);
    }

    public FieldHistoryArchiveBatch(Integer retentionDays) {
        this.retentionDays = retentionDays;
    }

    // ----- Schedulable entry point -------------------------------------
    public void execute(SchedulableContext sc) {
        Database.executeBatch(this, 200);
    }

    // ----- Batchable ---------------------------------------------------
    public Database.QueryLocator start(Database.BatchableContext bc) {
        String soql =
            'SELECT Id, Object_Name__c, Record_Id__c, Field_Name__c, Field_Type__c,' +
            ' Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,' +
            ' Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,' +
            ' Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,' +
            ' Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,' +
            ' Old_Reference_Value__c, New_Reference_Value__c, Operation__c, Changed_By__c,' +
            ' Change_Timestamp__c, Transaction_Id__c, CreatedDate' +
            ' FROM Custom_Field_History__c';
        if (retentionDays != null && retentionDays > 0) {
            Datetime cutoff = System.now().addDays(-retentionDays);
            soql += ' WHERE CreatedDate < :cutoff';
        }
        return Database.getQueryLocator(soql);
    }

    public void execute(Database.BatchableContext bc, List<Custom_Field_History__c> scope) {
        if (scope == null || scope.isEmpty()) {
            return;
        }

        List<Custom_Field_History_Archive__b> archives = new List<Custom_Field_History_Archive__b>();
        for (Custom_Field_History__c r : scope) {
            archives.add(toArchive(r));
        }

        List<Custom_Field_History__c> toDelete = new List<Custom_Field_History__c>();

        if (Test.isRunningTest()) {
            // Big Object DML (insertImmediate) is not supported in Apex tests, so we
            // simulate full success to exercise the delete / storage-reclaim path.
            toDelete.addAll(scope);
            archivedCount += scope.size();
        } else {
            List<Database.SaveResult> results = Database.insertImmediate(archives);
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    toDelete.add(scope[i]);
                    archivedCount++;
                } else {
                    failedCount++;
                    for (Database.Error err : results[i].getErrors()) {
                        System.debug(LoggingLevel.ERROR,
                            'FieldHistoryArchiveBatch failed to archive ' + scope[i].Id + ': ' +
                            err.getStatusCode() + ' - ' + err.getMessage());
                    }
                }
            }
        }

        if (!toDelete.isEmpty()) {
            // Hard delete so the storage is actually reclaimed (not just moved to the bin).
            Database.delete(toDelete, false);
            Database.emptyRecycleBin(toDelete);
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug(LoggingLevel.INFO,
            'FieldHistoryArchiveBatch complete. Archived=' + archivedCount +
            ', Failed=' + failedCount);
    }

    /** Maps a source audit row to its Big Object archive counterpart. */
    @TestVisible
    private static Custom_Field_History_Archive__b toArchive(Custom_Field_History__c r) {
        // Change_Timestamp__c is an index (required) field; fall back to CreatedDate
        // on the rare chance the source value is null so the archive write still succeeds.
        Datetime changeTs = r.Change_Timestamp__c != null ? r.Change_Timestamp__c : r.CreatedDate;
        Custom_Field_History_Archive__b archive = new Custom_Field_History_Archive__b(
            Object_Name__c = r.Object_Name__c,
            Record_Id__c = r.Record_Id__c,
            Field_Name__c = r.Field_Name__c,
            Change_Timestamp__c = changeTs,
            Operation__c = r.Operation__c,
            Changed_By__c = r.Changed_By__c == null ? null : String.valueOf(r.Changed_By__c),
            Transaction_Id__c = r.Transaction_Id__c,
            Original_Created_Date__c = r.CreatedDate
        );
        FieldHistoryValueMapper.copyToArchive(r, archive);
        return archive;
    }
}
