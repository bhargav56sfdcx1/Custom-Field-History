@IsTest
private class FieldHistoryValueMapperTest {
    @IsTest
    static void routesTypedValuesAndFallsBackWhenTooLong() {
        Custom_Field_History__c currencyRow = new Custom_Field_History__c(Operation__c = 'Update');
        FieldHistoryValueMapper.apply(currencyRow, 'CURRENCY', '10.50', '20');
        System.assertEquals(10.50, currencyRow.Old_Currency_Value__c);
        System.assertEquals(20, currencyRow.New_Currency_Value__c);
        System.assertEquals('CURRENCY', currencyRow.Field_Type__c);
        System.assertEquals('10.50', FieldHistoryValueMapper.displayOld(currencyRow));

        Custom_Field_History__c refRow = new Custom_Field_History__c(Operation__c = 'Update');
        FieldHistoryValueMapper.apply(refRow, 'REFERENCE', '001000000000001AAA', '001000000000002AAA');
        System.assertEquals('001000000000001AAA', refRow.Old_Reference_Value__c);
        System.assertEquals('001000000000002AAA', FieldHistoryValueMapper.displayNew(refRow));

        Custom_Field_History__c boolRow = new Custom_Field_History__c(Operation__c = 'Update');
        FieldHistoryValueMapper.apply(boolRow, 'BOOLEAN', 'false', 'true');
        System.assertEquals(false, boolRow.Old_Boolean_Value__c);
        System.assertEquals(true, boolRow.New_Boolean_Value__c);
        System.assertEquals('false', FieldHistoryValueMapper.displayOld(boolRow));

        Custom_Field_History__c dateRow = new Custom_Field_History__c(Operation__c = 'Update');
        FieldHistoryValueMapper.apply(dateRow, 'DATE', '2026-01-01', '2026-02-02');
        System.assertEquals(Date.newInstance(2026, 1, 1), dateRow.Old_Date_Value__c);
        System.assertEquals(Date.newInstance(2026, 2, 2), dateRow.New_Date_Value__c);

        String longText = 'x'.leftPad(300, 'x');
        Custom_Field_History__c textRow = new Custom_Field_History__c(Operation__c = 'Update');
        FieldHistoryValueMapper.apply(textRow, 'TEXTAREA', 'short', longText);
        System.assertEquals(longText, textRow.New_Long_Text_Value__c, 'Over 255 characters uses long text');
        System.assertEquals(null, textRow.New_Text_Value__c);

        Custom_Field_History__c picklistRow = new Custom_Field_History__c(Operation__c = 'Update');
        FieldHistoryValueMapper.apply(picklistRow, 'PICKLIST', 'Hot', 'Warm');
        System.assertEquals('Hot', picklistRow.Old_Picklist_Value__c);
        System.assertEquals('Warm', picklistRow.New_Picklist_Value__c);
    }

    @IsTest
    static void archiveMirrorsTypedColumns() {
        Custom_Field_History__c src = new Custom_Field_History__c(
            Operation__c = 'Update',
            Field_Type__c = 'CURRENCY',
            Old_Currency_Value__c = 5,
            New_Currency_Value__c = 9,
            Old_Date_Value__c = Date.newInstance(2026, 3, 4),
            Old_Boolean_Value__c = false,
            New_Boolean_Value__c = true,
            Old_Reference_Value__c = '001000000000001AAA'
        );
        src.Field_Type__c = 'BOOLEAN';
        Custom_Field_History_Archive__b archive = new Custom_Field_History_Archive__b();
        FieldHistoryValueMapper.copyToArchive(src, archive);

        System.assertEquals('BOOLEAN', archive.Field_Type__c);
        System.assertEquals(5, archive.Old_Currency_Value__c, 'Currency mirrored as a number');
        System.assertEquals(9, archive.New_Currency_Value__c);
        System.assertEquals(Date.newInstance(2026, 3, 4), archive.Old_Date_Value__c.date(), 'Date mirrored as date/time');
        System.assertEquals('false', archive.Old_Boolean_Value__c, 'Checkbox mirrored as text');
        System.assertEquals('true', archive.New_Boolean_Value__c);
        System.assertEquals('001000000000001AAA', archive.Old_Reference_Value__c);
    }

    @IsTest
    static void createHidesDefaultOldCheckbox() {
        Custom_Field_History__c created = new Custom_Field_History__c(Operation__c = 'Create', Field_Type__c = 'BOOLEAN');
        FieldHistoryValueMapper.apply(created, 'BOOLEAN', null, 'true');
        System.assertEquals(null, FieldHistoryValueMapper.displayOld(created), 'Create has no old checkbox value');
        System.assertEquals('true', FieldHistoryValueMapper.displayNew(created));
    }
}
