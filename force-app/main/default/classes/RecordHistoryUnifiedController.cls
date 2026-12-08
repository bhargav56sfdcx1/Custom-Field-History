/**
 * One history list for a record page.
 *
 * The record id decides the object. Rows are read from Salesforce field history
 * (AccountHistory, ContactHistory, and the matching history object), the live
 * Custom_Field_History__c audit rows, and Custom_Field_History_Archive__b.
 * Filters and sort run after the three reads are merged, then the page is sliced.
 */
public with sharing class RecordHistoryUnifiedController {

    public static final String SOURCE_SALESFORCE = 'Salesforce History';
    public static final String SOURCE_AUDIT = 'Audit Trail';
    public static final String SOURCE_ARCHIVE = 'Archive';

    private static final Integer DEFAULT_PAGE_SIZE = 50;
    private static final Integer MAX_PAGE_SIZE = 200;
    private static final Integer SCAN_LIMIT = 500;

    public class HistoryRow {
        @AuraEnabled public String id;
        @AuraEnabled public String source;
        @AuraEnabled public String fieldName;
        @AuraEnabled public String fieldType;
        @AuraEnabled public String oldValue;
        @AuraEnabled public String newValue;
        @AuraEnabled public String operation;
        @AuraEnabled public String changedById;
        @AuraEnabled public String changedByName;
        @AuraEnabled public String changedByUrl;
        @AuraEnabled public Datetime changeTimestamp;
    }

    public class HistoryPage {
        @AuraEnabled public List<HistoryRow> rows = new List<HistoryRow>();
        @AuraEnabled public Integer totalCount;
        @AuraEnabled public String endCursor;
        @AuraEnabled public Boolean hasMore = false;
        @AuraEnabled public Boolean truncated = false;
    }

    public class Filters {
        @AuraEnabled public String operation { get; set; }
        @AuraEnabled public String userSearch { get; set; }
        @AuraEnabled public String startDate { get; set; }
        @AuraEnabled public String endDate { get; set; }
        @AuraEnabled public String sortField { get; set; }
        @AuraEnabled public String sortDirection { get; set; }
    }

    @AuraEnabled
    public static HistoryPage getUnifiedHistory(
        String recordId,
        String objectApiName,
        Filters filters,
        Integer pageSize,
        String cursor
    ) {
        try {
            if (String.isBlank(recordId)) {
                throw newAura('A record id is required.');
            }
            Id typedId = parseId(recordId);
            String objectApi = objectApiFor(typedId, objectApiName);
            String recordKey = String.valueOf(typedId);

            Filters f = filters == null ? new Filters() : filters;
            Integer lim = normalizePageSize(pageSize);
            Integer skip = parseSkip(cursor);
            String operation = normalizeOperation(f.operation);
            Datetime startDt = parseStart(f.startDate);
            Datetime endDt = parseEnd(f.endDate);
            Set<String> userIds = resolveUserIds(f.userSearch);

            HistoryPage page = new HistoryPage();
            if (userIds != null && userIds.isEmpty()) {
                page.totalCount = 0;
                return page;
            }

            List<HistoryRow> matched = new List<HistoryRow>();
            page.truncated = addSalesforceHistory(matched, typedId, objectApi, operation, userIds, startDt, endDt);
            page.truncated = addAuditTrail(matched, objectApi, recordKey, operation, userIds, startDt, endDt) || page.truncated;
            page.truncated = addArchive(matched, objectApi, recordKey, operation, userIds, startDt, endDt) || page.truncated;

            matched.sort(new RowOrder(normalizeSortField(f.sortField), !isAscending(f.sortDirection)));
            page.totalCount = matched.size();
            Integer startAt = Math.min(skip, matched.size());
            Integer last = Math.min(startAt + lim, matched.size());
            for (Integer i = startAt; i < last; i++) {
                page.rows.add(matched[i]);
            }
            page.hasMore = last < matched.size();
            if (page.hasMore) {
                page.endCursor = JSON.serialize(new Map<String, Object>{ 'skip' => last });
            }
            return page;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw newAura(e.getMessage());
        }
    }

    private static Boolean addSalesforceHistory(
        List<HistoryRow> matched,
        Id recordId,
        String objectApi,
        String operation,
        Set<String> userIds,
        Datetime startDt,
        Datetime endDt
    ) {
        String historyName = historyObjectName(objectApi);
        Schema.SObjectType historyType = historyTypeFor(historyName);
        if (historyType == null) {
            return false;
        }
        Schema.DescribeSObjectResult historyDescribe = historyType.getDescribe();
        if (!historyDescribe.isQueryable()) {
            return false;
        }
        String parentField = parentIdField(historyDescribe, recordId.getSObjectType());
        if (parentField == null) {
            return false;
        }

        String soql =
            'SELECT Id, Field, OldValue, NewValue, CreatedDate, CreatedById, CreatedBy.Name' +
            ' FROM ' + historyName +
            ' WHERE ' + parentField + ' = :recordId';
        if (startDt != null) {
            soql += ' AND CreatedDate >= :startDt';
        }
        if (endDt != null) {
            soql += ' AND CreatedDate <= :endDt';
        }
        Integer fetchLim = SCAN_LIMIT;
        soql += ' ORDER BY CreatedDate DESC LIMIT :fetchLim';

        List<SObject> rows = Database.query(soql);
        for (SObject row : rows) {
            String changedById = (String) row.get('CreatedById');
            if (userIds != null && !userIds.contains(changedById)) {
                continue;
            }
            String rowOperation = standardOperation((String) row.get('Field'));
            if (operation != null && rowOperation != operation) {
                continue;
            }
            HistoryRow view = new HistoryRow();
            view.id = SOURCE_SALESFORCE + '|' + (String) row.get('Id');
            view.source = SOURCE_SALESFORCE;
            view.fieldName = standardFieldLabel((String) row.get('Field'));
            view.oldValue = displayAny(row.get('OldValue'));
            view.newValue = displayAny(row.get('NewValue'));
            view.operation = rowOperation;
            view.changedById = changedById;
            SObject createdBy = row.getSObject('CreatedBy');
            view.changedByName = createdBy == null ? null : (String) createdBy.get('Name');
            view.changedByUrl = String.isBlank(changedById) ? null : '/' + changedById;
            view.changeTimestamp = (Datetime) row.get('CreatedDate');
            matched.add(view);
        }
        return rows.size() >= SCAN_LIMIT;
    }

    private static Boolean addAuditTrail(
        List<HistoryRow> matched,
        String objectApi,
        String recordId,
        String operation,
        Set<String> userIds,
        Datetime startDt,
        Datetime endDt
    ) {
        String soql =
            'SELECT Id, Field_Name__c, Field_Type__c, Operation__c, Change_Timestamp__c,' +
            ' Changed_By__c, Changed_By__r.Name,' +
            ' Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,' +
            ' Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,' +
            ' Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,' +
            ' Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,' +
            ' Old_Reference_Value__c, New_Reference_Value__c' +
            ' FROM Custom_Field_History__c' +
            ' WHERE Record_Id__c = :recordId' +
            ' AND Object_Name__c = :objectApi';
        if (operation != null) {
            soql += ' AND Operation__c = :operation';
        }
        if (startDt != null) {
            soql += ' AND Change_Timestamp__c >= :startDt';
        }
        if (endDt != null) {
            soql += ' AND Change_Timestamp__c <= :endDt';
        }
        Integer fetchLim = SCAN_LIMIT;
        soql += ' ORDER BY Change_Timestamp__c DESC LIMIT :fetchLim';

        List<Custom_Field_History__c> rows = Database.query(soql);
        for (Custom_Field_History__c row : rows) {
            if (userIds != null && !userIds.contains(row.Changed_By__c)) {
                continue;
            }
            HistoryRow view = new HistoryRow();
            view.id = SOURCE_AUDIT + '|' + row.Id;
            view.source = SOURCE_AUDIT;
            view.fieldName = row.Field_Name__c;
            view.fieldType = row.Field_Type__c;
            view.oldValue = FieldHistoryValueMapper.displayOld(row);
            view.newValue = FieldHistoryValueMapper.displayNew(row);
            view.operation = row.Operation__c;
            view.changedById = row.Changed_By__c;
            view.changedByName = row.Changed_By__r == null ? null : row.Changed_By__r.Name;
            view.changedByUrl = row.Changed_By__c == null ? null : '/' + row.Changed_By__c;
            view.changeTimestamp = row.Change_Timestamp__c;
            matched.add(view);
        }
        return rows.size() >= SCAN_LIMIT;
    }

    private static Boolean addArchive(
        List<HistoryRow> matched,
        String objectApi,
        String recordId,
        String operation,
        Set<String> userIds,
        Datetime startDt,
        Datetime endDt
    ) {
        String soql =
            'SELECT Object_Name__c, Record_Id__c, Field_Name__c, Field_Type__c,' +
            ' Change_Timestamp__c, Operation__c, Changed_By__c,' +
            ' Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,' +
            ' Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,' +
            ' Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,' +
            ' Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,' +
            ' Old_Reference_Value__c, New_Reference_Value__c' +
            ' FROM Custom_Field_History_Archive__b' +
            ' WHERE Object_Name__c = :objectApi' +
            ' AND Record_Id__c = :recordId';
        if (startDt != null) {
            soql += ' AND Change_Timestamp__c >= :startDt';
        } else if (endDt != null) {
            soql += ' AND Change_Timestamp__c <= :endDt';
        }
        Integer fetchLim = SCAN_LIMIT;
        soql += ' LIMIT :fetchLim';

        List<Custom_Field_History_Archive__b> rows = Database.query(soql);
        Set<Id> nameIds = new Set<Id>();
        List<HistoryRow> archiveRows = new List<HistoryRow>();
        for (Custom_Field_History_Archive__b row : rows) {
            if (!withinDates(row.Change_Timestamp__c, startDt, endDt)) {
                continue;
            }
            if (userIds != null && !userIds.contains(row.Changed_By__c)) {
                continue;
            }
            if (operation != null && row.Operation__c != operation) {
                continue;
            }
            HistoryRow view = new HistoryRow();
            String stamp = row.Change_Timestamp__c == null ? '' : String.valueOf(row.Change_Timestamp__c.getTime());
            view.id = SOURCE_ARCHIVE + '|' + row.Field_Name__c + '|' + stamp;
            view.source = SOURCE_ARCHIVE;
            view.fieldName = row.Field_Name__c;
            view.fieldType = row.Field_Type__c;
            view.oldValue = displayArchiveSide(row, true);
            view.newValue = displayArchiveSide(row, false);
            view.operation = row.Operation__c;
            view.changedById = row.Changed_By__c;
            view.changedByUrl = userUrl(row.Changed_By__c);
            view.changeTimestamp = row.Change_Timestamp__c;
            if (isUserId(row.Changed_By__c)) {
                nameIds.add((Id) row.Changed_By__c);
            }
            archiveRows.add(view);
        }
        Map<Id, User> people = nameIds.isEmpty()
            ? new Map<Id, User>()
            : new Map<Id, User>([SELECT Name FROM User WHERE Id IN :nameIds]);
        for (HistoryRow view : archiveRows) {
            if (isUserId(view.changedById) && people.containsKey((Id) view.changedById)) {
                view.changedByName = people.get((Id) view.changedById).Name;
            } else {
                view.changedByName = view.changedById;
            }
            matched.add(view);
        }
        return rows.size() >= SCAN_LIMIT;
    }

    /** Account becomes AccountHistory. Contact becomes ContactHistory. A custom object drops __c. */
    @TestVisible
    private static String historyObjectName(String objectApi) {
        if (objectApi.endsWith('__c')) {
            return objectApi.substring(0, objectApi.length() - 3) + '__History';
        }
        return objectApi + 'History';
    }

    /**
     * The record page passes the object it is placed on. That name is used when it
     * matches the record. Otherwise the id's own type is used.
     */
    private static String objectApiFor(Id recordId, String objectApiName) {
        String fromRecord = recordId.getSObjectType().getDescribe().getName();
        if (String.isNotBlank(objectApiName) && objectApiName.trim().equalsIgnoreCase(fromRecord)) {
            return fromRecord;
        }
        return fromRecord;
    }

    private static Schema.SObjectType historyTypeFor(String historyName) {
        Type candidate = Type.forName('Schema.' + historyName);
        if (candidate == null) {
            return null;
        }
        try {
            return ((SObject) candidate.newInstance()).getSObjectType();
        } catch (Exception e) {
            return null;
        }
    }

    private static String parentIdField(
        Schema.DescribeSObjectResult historyDescribe,
        Schema.SObjectType parentType
    ) {
        for (Schema.SObjectField field : historyDescribe.fields.getMap().values()) {
            Schema.DescribeFieldResult described = field.getDescribe();
            if (described.getType() != Schema.DisplayType.REFERENCE) {
                continue;
            }
            for (Schema.SObjectType referenced : described.getReferenceTo()) {
                if (referenced == parentType) {
                    return described.getName();
                }
            }
        }
        return null;
    }

    private static String standardOperation(String fieldName) {
        if (fieldName != null && fieldName.equalsIgnoreCase('created')) {
            return FieldHistoryService.OP_CREATE;
        }
        return FieldHistoryService.OP_UPDATE;
    }

    private static String standardFieldLabel(String fieldName) {
        if (fieldName != null && fieldName.equalsIgnoreCase('created')) {
            return 'Created';
        }
        return fieldName;
    }

    private static String displayAny(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Datetime) {
            return String.valueOf((Datetime) value);
        }
        return String.valueOf(value);
    }

    private static String displayArchiveSide(Custom_Field_History_Archive__b row, Boolean oldSide) {
        String longText = oldSide ? row.Old_Long_Text_Value__c : row.New_Long_Text_Value__c;
        String text = oldSide ? row.Old_Text_Value__c : row.New_Text_Value__c;
        String picklist = oldSide ? row.Old_Picklist_Value__c : row.New_Picklist_Value__c;
        String reference = oldSide ? row.Old_Reference_Value__c : row.New_Reference_Value__c;
        Decimal currencyValue = oldSide ? row.Old_Currency_Value__c : row.New_Currency_Value__c;
        Decimal numberValue = oldSide ? row.Old_Number_Value__c : row.New_Number_Value__c;
        Datetime dateValue = oldSide ? row.Old_Date_Value__c : row.New_Date_Value__c;
        Datetime dateTimeValue = oldSide ? row.Old_DateTime_Value__c : row.New_DateTime_Value__c;
        String booleanValue = oldSide ? row.Old_Boolean_Value__c : row.New_Boolean_Value__c;
        Boolean hideBoolean = oldSide
            ? row.Operation__c == 'Create' || row.Operation__c == 'Undelete'
            : row.Operation__c == 'Delete';
        if (String.isNotBlank(longText)) {
            return longText;
        }
        if (String.isNotBlank(text)) {
            return text;
        }
        if (String.isNotBlank(picklist)) {
            return picklist;
        }
        if (String.isNotBlank(reference)) {
            return reference;
        }
        if (currencyValue != null) {
            return String.valueOf(currencyValue);
        }
        if (numberValue != null) {
            return String.valueOf(numberValue);
        }
        if (dateValue != null) {
            return dateValue.format('yyyy-MM-dd');
        }
        if (dateTimeValue != null) {
            return String.valueOf(dateTimeValue);
        }
        if (!hideBoolean && String.isNotBlank(booleanValue)) {
            return booleanValue;
        }
        return null;
    }

    private static Boolean withinDates(Datetime stamp, Datetime startDt, Datetime endDt) {
        if (startDt == null && endDt == null) {
            return true;
        }
        if (stamp == null) {
            return false;
        }
        if (startDt != null && stamp < startDt) {
            return false;
        }
        if (endDt != null && stamp > endDt) {
            return false;
        }
        return true;
    }

    private static Id parseId(String recordId) {
        try {
            return (Id) recordId.trim();
        } catch (Exception e) {
            throw newAura('A valid record id is required.');
        }
    }

    private static String normalizeOperation(String operation) {
        if (String.isBlank(operation)) {
            return null;
        }
        String trimmed = operation.trim();
        if (trimmed == FieldHistoryService.OP_CREATE
            || trimmed == FieldHistoryService.OP_UPDATE
            || trimmed == FieldHistoryService.OP_DELETE
            || trimmed == FieldHistoryService.OP_UNDELETE) {
            return trimmed;
        }
        return null;
    }

    private static String normalizeSortField(String sortField) {
        if (sortField == 'fieldName'
            || sortField == 'operation'
            || sortField == 'changedByName'
            || sortField == 'source'
            || sortField == 'oldValue'
            || sortField == 'newValue'
            || sortField == 'changeTimestamp') {
            return sortField;
        }
        return 'changeTimestamp';
    }

    private static Boolean isAscending(String sortDirection) {
        return sortDirection != null && sortDirection.equalsIgnoreCase('asc');
    }

    /** Null means no user filter. An empty set means the name matched nobody. */
    private static Set<String> resolveUserIds(String userSearch) {
        if (String.isBlank(userSearch)) {
            return null;
        }
        String userLike = '%' + userSearch.trim() + '%';
        Set<String> ids = new Set<String>();
        for (User person : [SELECT Id FROM User WHERE Name LIKE :userLike LIMIT 50]) {
            ids.add(String.valueOf(person.Id));
        }
        return ids;
    }

    private static Boolean isUserId(String value) {
        if (String.isBlank(value) || (value.length() != 15 && value.length() != 18)) {
            return false;
        }
        try {
            return ((Id) value).getSObjectType() == User.SObjectType;
        } catch (Exception e) {
            return false;
        }
    }

    private static String userUrl(String changedBy) {
        return isUserId(changedBy) ? '/' + changedBy : null;
    }

    private static Integer normalizePageSize(Integer pageSize) {
        if (pageSize == null || pageSize <= 0) {
            return DEFAULT_PAGE_SIZE;
        }
        return Math.min(pageSize, MAX_PAGE_SIZE);
    }

    private static Integer parseSkip(String cursor) {
        if (String.isBlank(cursor)) {
            return 0;
        }
        try {
            Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(cursor);
            Object skip = parsed.get('skip');
            if (skip == null) {
                return 0;
            }
            return Math.max(0, Integer.valueOf(String.valueOf(skip)));
        } catch (Exception e) {
            return 0;
        }
    }

    private static Datetime parseStart(String isoDate) {
        Date d = parseDate(isoDate);
        return d == null ? null : Datetime.newInstance(d, Time.newInstance(0, 0, 0, 0));
    }

    private static Datetime parseEnd(String isoDate) {
        Date d = parseDate(isoDate);
        return d == null ? null : Datetime.newInstance(d, Time.newInstance(23, 59, 59, 999));
    }

    private static Date parseDate(String isoDate) {
        if (String.isBlank(isoDate)) {
            return null;
        }
        try {
            return Date.valueOf(isoDate.trim());
        } catch (Exception e) {
            return null;
        }
    }

    private class RowOrder implements Comparator<HistoryRow> {
        private String sortField;
        private Boolean descending;

        private RowOrder(String sortField, Boolean descending) {
            this.sortField = sortField;
            this.descending = descending;
        }

        public Integer compare(HistoryRow a, HistoryRow b) {
            Integer result = compareText(textValue(a), textValue(b));
            if (result == 0 && sortField != 'changeTimestamp') {
                result = compareText(stampText(a), stampText(b));
            }
            return descending ? -result : result;
        }

        private String textValue(HistoryRow row) {
            if (sortField == 'fieldName') {
                return row.fieldName;
            }
            if (sortField == 'operation') {
                return row.operation;
            }
            if (sortField == 'changedByName') {
                return row.changedByName;
            }
            if (sortField == 'source') {
                return row.source;
            }
            if (sortField == 'oldValue') {
                return row.oldValue;
            }
            if (sortField == 'newValue') {
                return row.newValue;
            }
            return stampText(row);
        }

        private String stampText(HistoryRow row) {
            if (row.changeTimestamp == null) {
                return '';
            }
            return String.valueOf(row.changeTimestamp.getTime()).leftPad(18, '0');
        }

        private Integer compareText(String left, String right) {
            String a = left == null ? '' : left.toLowerCase();
            String b = right == null ? '' : right.toLowerCase();
            return a.compareTo(b);
        }
    }

    private static AuraHandledException newAura(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}
