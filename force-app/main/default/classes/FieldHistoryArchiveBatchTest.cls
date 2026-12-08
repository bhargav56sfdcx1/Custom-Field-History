@IsTest
private class FieldHistoryArchiveBatchTest {

    @TestSetup
    static void setup() {
        List<Custom_Field_History__c> rows = new List<Custom_Field_History__c>();
        for (Integer i = 0; i < 5; i++) {
            rows.add(new Custom_Field_History__c(
                Object_Name__c = 'Account',
                Record_Id__c = '001000000000001AAA',
                Field_Name__c = 'Name',
                Field_Type__c = 'STRING',
                Old_Text_Value__c = 'Old ' + i,
                New_Text_Value__c = 'New ' + i,
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now().addMinutes(-i),
                Transaction_Id__c = 'TXN-' + i
            ));
        }
        insert rows;
    }

    @IsTest
    static void archivesAndHardDeletesSource() {
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Account' };
        ageAllRows(8);

        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(7), 200);
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'Rows older than 7 days should be archived and removed'
        );
    }

    @IsTest
    static void defaultRetentionKeepsRowsNewerThanSevenDays() {
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Account' };

        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
        Test.stopTest();

        System.assertEquals(
            5,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'The default 7-day window leaves history created today in place'
        );
    }

    @IsTest
    static void onlyRowsOlderThanChosenDaysAreArchived() {
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Account' };
        List<Custom_Field_History__c> rows = [SELECT Id FROM Custom_Field_History__c ORDER BY Transaction_Id__c];
        Test.setCreatedDate(rows[0].Id, Datetime.now().addDays(-10));
        Test.setCreatedDate(rows[1].Id, Datetime.now().addDays(-8));

        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(7), 200);
        Test.stopTest();

        System.assertEquals(
            3,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'Only the two rows older than 7 days should move to the Big Object'
        );
    }

    @IsTest
    static void mappingPreservesStructureAndCreatedDate() {
        Custom_Field_History__c r = [
            SELECT Id, Object_Name__c, Record_Id__c, Field_Name__c, Field_Type__c,
                   Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,
                   Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,
                   Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,
                   Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,
                   Old_Reference_Value__c, New_Reference_Value__c, Operation__c, Changed_By__c,
                   Change_Timestamp__c, Transaction_Id__c, CreatedDate
            FROM Custom_Field_History__c
            LIMIT 1
        ];

        Custom_Field_History_Archive__b a = FieldHistoryArchiveBatch.toArchive(r);

        System.assertEquals(r.Object_Name__c, a.Object_Name__c, 'Object name copied');
        System.assertEquals(r.Record_Id__c, a.Record_Id__c, 'Record id copied');
        System.assertEquals(r.Field_Name__c, a.Field_Name__c, 'Field name copied');
        System.assertEquals(r.Change_Timestamp__c, a.Change_Timestamp__c, 'Timestamp copied');
        System.assertEquals(r.Old_Text_Value__c, a.Old_Text_Value__c, 'Old text copied');
        System.assertEquals(r.New_Text_Value__c, a.New_Text_Value__c, 'New text copied');
        System.assertEquals(r.Field_Type__c, a.Field_Type__c, 'Field type copied');
        System.assertEquals(r.Operation__c, a.Operation__c, 'Operation copied');
        System.assertEquals(String.valueOf(r.Changed_By__c), a.Changed_By__c, 'Changed by copied');
        System.assertEquals(r.Transaction_Id__c, a.Transaction_Id__c, 'Transaction id copied');
        System.assertEquals(r.CreatedDate, a.Original_Created_Date__c, 'Original CreatedDate preserved');
    }

    @IsTest
    static void toArchiveMapsEveryChangedValue() {
        Datetime oldStamp = Datetime.newInstance(2026, 1, 2, 3, 4, 5);
        Datetime newStamp = Datetime.newInstance(2026, 6, 7, 8, 9, 10);
        Custom_Field_History__c r = new Custom_Field_History__c(
            Object_Name__c = 'Account',
            Record_Id__c = '001000000000001AAA',
            Field_Name__c = 'Name',
            Field_Type__c = 'BOOLEAN',
            Operation__c = 'Update',
            Old_Text_Value__c = 'Old text',
            New_Text_Value__c = 'New text',
            Old_Long_Text_Value__c = 'Old long',
            New_Long_Text_Value__c = 'New long',
            Old_Number_Value__c = 1.25,
            New_Number_Value__c = 2.50,
            Old_Currency_Value__c = 3,
            New_Currency_Value__c = 4.5,
            Old_Picklist_Value__c = 'Hot',
            New_Picklist_Value__c = 'Cold',
            Old_Date_Value__c = Date.newInstance(2026, 1, 2),
            New_Date_Value__c = Date.newInstance(2026, 3, 4),
            Old_DateTime_Value__c = oldStamp,
            New_DateTime_Value__c = newStamp,
            Old_Boolean_Value__c = false,
            New_Boolean_Value__c = true,
            Old_Reference_Value__c = '001000000000001AAA',
            New_Reference_Value__c = '001000000000002AAA',
            Change_Timestamp__c = newStamp,
            Transaction_Id__c = 'TXN-ALL'
        );

        Custom_Field_History_Archive__b a = FieldHistoryArchiveBatch.toArchive(r);

        System.assertEquals('Old text', a.Old_Text_Value__c);
        System.assertEquals('New text', a.New_Text_Value__c);
        System.assertEquals('Old long', a.Old_Long_Text_Value__c);
        System.assertEquals('New long', a.New_Long_Text_Value__c);
        System.assertEquals(1.25, a.Old_Number_Value__c);
        System.assertEquals(2.50, a.New_Number_Value__c);
        System.assertEquals(3, a.Old_Currency_Value__c);
        System.assertEquals(4.5, a.New_Currency_Value__c);
        System.assertEquals('Hot', a.Old_Picklist_Value__c);
        System.assertEquals('Cold', a.New_Picklist_Value__c);
        System.assertEquals(Date.newInstance(2026, 1, 2), a.Old_Date_Value__c.date());
        System.assertEquals(Date.newInstance(2026, 3, 4), a.New_Date_Value__c.date());
        System.assertEquals(oldStamp, a.Old_DateTime_Value__c);
        System.assertEquals(newStamp, a.New_DateTime_Value__c);
        System.assertEquals('false', a.Old_Boolean_Value__c);
        System.assertEquals('true', a.New_Boolean_Value__c);
        System.assertEquals('001000000000001AAA', a.Old_Reference_Value__c);
        System.assertEquals('001000000000002AAA', a.New_Reference_Value__c);
    }

    @IsTest
    static void retentionKeepsRecentRows() {
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Account' };
        // Cutoff is ~10 years ago, so none of the freshly-created rows qualify.
        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(3650), 200);
        Test.stopTest();

        System.assertEquals(
            5,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'Recent rows within the retention window should be kept'
        );
    }

    @IsTest
    static void schedulableTriggersBatch() {
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Account' };
        ageAllRows(4000);

        Test.startTest();
        new FieldHistoryArchiveBatch().execute((SchedulableContext) null);
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'Scheduled run should archive rows older than the retention window'
        );
    }

    private static void ageAllRows(Integer daysOld) {
        for (Custom_Field_History__c row : [SELECT Id FROM Custom_Field_History__c]) {
            Test.setCreatedDate(row.Id, Datetime.now().addDays(-daysOld));
        }
    }

    @IsTest
    static void disabledJobArchivesNothing() {
        FieldHistoryArchiveBatch.forceJobDisabled = true;

        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
        Test.stopTest();

        System.assertEquals(
            5,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'A stopped archive job leaves every history row in place'
        );
    }

    @IsTest
    static void trackedObjectIsNotArchivedUntilSelected() {
        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
        Test.stopTest();

        System.assertEquals(
            5,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'History tracking alone does not make Account available for archive'
        );
    }

    @IsTest
    static void onlySelectedObjectsAreArchived() {
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Contact' };

        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
        Test.stopTest();

        System.assertEquals(
            5,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'Account rows stay when only Contact is available to the batch'
        );
    }

    @IsTest
    static void runDetailsSummarizeTimeUserObjectsAndFailures() {
        FieldHistoryArchiveBatch batch = new FieldHistoryArchiveBatch();
        batch.captureRunner();
        batch.objectsConsidered.add('Contact');
        batch.objectsConsidered.add('Account');
        Id failedId = UserInfo.getUserId();
        batch.noteArchived('Account');
        batch.noteArchived('Account');
        batch.noteFailure(failedId, 'Account', 'REQUIRED_FIELD_MISSING - Name');

        String details = batch.buildRunDetails();
        String profileName = [
            SELECT Profile.Name
            FROM User
            WHERE Id = :UserInfo.getUserId()
        ].Profile.Name;

        System.assert(details.contains('Run at:'), details);
        System.assert(details.contains(UserInfo.getTimeZone().getID()), details);
        System.assert(details.contains(UserInfo.getName()), details);
        System.assert(details.contains(UserInfo.getUserName()), details);
        System.assert(details.contains(profileName), details);
        System.assert(details.contains('Objects considered (2): Account, Contact'), details);
        System.assert(details.contains('Account: 2 archived, 1 failed'), details);
        System.assert(details.contains('Contact: 0 archived, 0 failed'), details);
        System.assert(
            details.contains(String.valueOf(failedId) + ' (Account): REQUIRED_FIELD_MISSING - Name'),
            details
        );

        batch.finish(null);
        System.assertEquals(details, batch.runDetails, 'Finish keeps the same summary');
    }

    @IsTest
    static void zeroRetentionArchivesRowsCreatedToday() {
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Account' };

        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(0), 200);
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'A zero-day window archives rows created in this run'
        );
    }

    @IsTest
    static void runDetailsReportWhenNothingWasArchived() {
        FieldHistoryArchiveBatch batch = new FieldHistoryArchiveBatch();
        batch.captureRunner();
        batch.skipReason = 'No objects are selected for archive.';

        String details = batch.buildRunDetails();

        System.assert(details.contains('Objects considered (0): none'), details);
        System.assert(details.contains('No objects are selected for archive.'), details);
        System.assert(details.contains('Records by object:\nnone'), details);
        System.assert(details.contains('Failed records: none'), details);
    }
}
