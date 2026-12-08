/**
 * Read API for the Field History Archive tab.
 *
 * Custom_Field_History_Archive__b is a Big Object. Its index starts with
 * Object_Name__c, then Record_Id__c, then Change_Timestamp__c, so every query
 * filters the object first and adds a record id when one was typed. Date
 * bounds are applied in SOQL only together with that record id. Changed-by
 * is matched in Apex because that field is not part of the index.
 *
 * A single search reads at most SCAN_LIMIT rows per object. The tab shows
 * those rows newest first, in pages of 50.
 */
public with sharing class FieldHistoryArchiveListController {

    public static final String ARCHIVE_JOB_OBJECT = 'Archive Job';
    public static final String ARCHIVE_JOB_FIELD = 'Batch Run Details';

    private static final Integer DEFAULT_PAGE_SIZE = 50;
    private static final Integer MAX_PAGE_SIZE = 200;
    private static final Integer SCAN_LIMIT = 200;

    public class HistoryRow {
        @AuraEnabled public String id;
        @AuraEnabled public String objectName;
        @AuraEnabled public String recordId;
        @AuraEnabled public String recordUrl;
        @AuraEnabled public String fieldName;
        @AuraEnabled public String fieldType;
        @AuraEnabled public String oldValue;
        @AuraEnabled public String newValue;
        @AuraEnabled public String operation;
        @AuraEnabled public String changedById;
        @AuraEnabled public String changedByName;
        @AuraEnabled public String changedByUrl;
        @AuraEnabled public Datetime changeTimestamp;
        @AuraEnabled public String transactionId;
    }

    public class HistoryPage {
        @AuraEnabled public List<HistoryRow> rows = new List<HistoryRow>();
        @AuraEnabled public Integer totalCount;
        @AuraEnabled public String endCursor;
        @AuraEnabled public Boolean hasMore = false;
        /** True when the index scan stopped at SCAN_LIMIT for at least one object. */
        @AuraEnabled public Boolean truncated = false;
    }

    public class Filters {
        @AuraEnabled public String objectName { get; set; }
        @AuraEnabled public String recordId { get; set; }
        @AuraEnabled public String operation { get; set; }
        @AuraEnabled public String userSearch { get; set; }
        @AuraEnabled public String startDate { get; set; }
        @AuraEnabled public String endDate { get; set; }
    }

    @AuraEnabled
    public static HistoryPage getArchiveHistory(Filters filters, Integer pageSize, String cursor) {
        try {
            Filters f = filters == null ? new Filters() : filters;
            Integer lim = normalizePageSize(pageSize);
            Integer skip = parseSkip(cursor);
            String recordId = String.isBlank(f.recordId) ? null : f.recordId.trim();
            String operation = normalizeOperation(f.operation);
            Datetime startDt = parseStart(f.startDate);
            Datetime endDt = parseEnd(f.endDate);
            Set<String> userIds = resolveUserIds(f.userSearch);
            if (userIds != null && userIds.isEmpty()) {
                HistoryPage empty = new HistoryPage();
                empty.totalCount = 0;
                return empty;
            }

            List<Custom_Field_History_Archive__b> scanned = new List<Custom_Field_History_Archive__b>();
            Boolean truncated = false;
            for (String objectName : objectsToScan(f.objectName)) {
                List<Custom_Field_History_Archive__b> slice =
                    queryObject(objectName, recordId, startDt, endDt);
                if (slice.size() >= SCAN_LIMIT) {
                    truncated = true;
                }
                scanned.addAll(slice);
            }

            List<Custom_Field_History_Archive__b> matched = new List<Custom_Field_History_Archive__b>();
            for (Custom_Field_History_Archive__b row : scanned) {
                if (!withinDates(row, startDt, endDt)) {
                    continue;
                }
                if (userIds != null && !userIds.contains(row.Changed_By__c)) {
                    continue;
                }
                if (operation != null && row.Operation__c != operation) {
                    continue;
                }
                matched.add(row);
            }
            matched.sort(new NewestFirst());

            HistoryPage page = new HistoryPage();
            page.totalCount = matched.size();
            page.truncated = truncated;
            Integer startAt = Math.min(skip, matched.size());
            Integer last = Math.min(startAt + lim, matched.size());
            Map<String, String> names = userNames(matched, startAt, last);
            for (Integer i = startAt; i < last; i++) {
                page.rows.add(toRow(matched[i], names));
            }
            page.hasMore = last < matched.size();
            if (page.hasMore) {
                page.endCursor = JSON.serialize(new Map<String, Object>{ 'skip' => last });
            }
            return page;
        } catch (Exception e) {
            throw newAura(e.getMessage());
        }
    }

    private static List<String> objectsToScan(String objectName) {
        if (String.isNotBlank(objectName)) {
            return new List<String>{ objectName.trim() };
        }
        List<String> names = new List<String>();
        Set<String> seen = new Set<String>();
        for (Field_History_Config__mdt cfg : FieldHistoryConfigProvider.getActiveConfigs()) {
            if (cfg == null || String.isBlank(cfg.Object_API_Name__c)) {
                continue;
            }
            if (cfg.Object_API_Name__c.equalsIgnoreCase(FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT)) {
                continue;
            }
            if (seen.add(cfg.Object_API_Name__c.toLowerCase())) {
                names.add(cfg.Object_API_Name__c.trim());
            }
        }
        if (seen.add(ARCHIVE_JOB_OBJECT.toLowerCase())) {
            names.add(ARCHIVE_JOB_OBJECT);
        }
        return names;
    }

    private static List<Custom_Field_History_Archive__b> queryObject(
        String objectName,
        String recordId,
        Datetime startDt,
        Datetime endDt
    ) {
        // Date bounds stay in SOQL only when Record_Id__c is also filtered.
        // A range is allowed on the last index field, which is then Change_Timestamp__c.
        String soql =
            'SELECT Object_Name__c, Record_Id__c, Field_Name__c, Field_Type__c,' +
            ' Change_Timestamp__c, Operation__c, Changed_By__c, Transaction_Id__c,' +
            ' Batch_Run_Details__c,' +
            ' Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,' +
            ' Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,' +
            ' Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,' +
            ' Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,' +
            ' Old_Reference_Value__c, New_Reference_Value__c' +
            ' FROM Custom_Field_History_Archive__b' +
            ' WHERE Object_Name__c = :objectName';
        if (String.isNotBlank(recordId)) {
            soql += ' AND Record_Id__c = :recordId';
            if (startDt != null) {
                soql += ' AND Change_Timestamp__c >= :startDt';
            } else if (endDt != null) {
                soql += ' AND Change_Timestamp__c <= :endDt';
            }
        }
        Integer fetchLim = SCAN_LIMIT;
        soql += ' LIMIT :fetchLim';
        return Database.query(soql);
    }

    private static Boolean withinDates(
        Custom_Field_History_Archive__b row,
        Datetime startDt,
        Datetime endDt
    ) {
        if (startDt == null && endDt == null) {
            return true;
        }
        if (row.Change_Timestamp__c == null) {
            return false;
        }
        if (startDt != null && row.Change_Timestamp__c < startDt) {
            return false;
        }
        if (endDt != null && row.Change_Timestamp__c > endDt) {
            return false;
        }
        return true;
    }

    /** Create, Update, Delete, or Undelete. Anything else is ignored. */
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

    /** Null means "no user filter". An empty set means the name matched nobody. */
    private static Set<String> resolveUserIds(String userSearch) {
        if (String.isBlank(userSearch)) {
            return null;
        }
        String userLike = '%' + userSearch.trim() + '%';
        Set<String> ids = new Set<String>();
        for (User person : [
            SELECT Id
            FROM User
            WHERE Name LIKE :userLike
            LIMIT 50
        ]) {
            ids.add(String.valueOf(person.Id));
        }
        return ids;
    }

    private static Map<String, String> userNames(
        List<Custom_Field_History_Archive__b> rows,
        Integer startAt,
        Integer last
    ) {
        Set<Id> ids = new Set<Id>();
        for (Integer i = startAt; i < last; i++) {
            String raw = rows[i].Changed_By__c;
            if (String.isBlank(raw) || raw.length() < 15) {
                continue;
            }
            try {
                ids.add((Id) raw);
            } catch (Exception e) {
                // Changed_By__c is text. A value that is not a user id is shown as-is.
            }
        }
        Map<String, String> names = new Map<String, String>();
        if (ids.isEmpty()) {
            return names;
        }
        for (User person : [SELECT Name FROM User WHERE Id IN :ids]) {
            names.put(String.valueOf(person.Id), person.Name);
        }
        return names;
    }

    @TestVisible
    private static HistoryRow toRow(Custom_Field_History_Archive__b row, Map<String, String> names) {
        HistoryRow view = new HistoryRow();
        String stamp = row.Change_Timestamp__c == null ? '' : String.valueOf(row.Change_Timestamp__c.getTime());
        view.id = row.Object_Name__c + '|' + row.Record_Id__c + '|' + stamp + '|' + row.Field_Name__c;
        view.objectName = row.Object_Name__c;
        view.recordId = row.Record_Id__c;
        view.recordUrl = recordUrl(row.Record_Id__c, row.Object_Name__c);
        view.fieldName = row.Field_Name__c;
        view.fieldType = row.Field_Type__c;
        view.oldValue = displayOld(row);
        view.newValue = displayNew(row);
        view.operation = row.Operation__c;
        view.changedById = row.Changed_By__c;
        view.changedByName = names == null ? null : names.get(row.Changed_By__c);
        if (String.isBlank(view.changedByName)) {
            view.changedByName = row.Changed_By__c;
        }
        view.changedByUrl = userUrl(row.Changed_By__c);
        view.changeTimestamp = row.Change_Timestamp__c;
        view.transactionId = row.Transaction_Id__c;
        return view;
    }

    private static String recordUrl(String recordId, String objectName) {
        if (String.isBlank(recordId) || objectName == ARCHIVE_JOB_OBJECT) {
            return null;
        }
        return '/' + recordId;
    }

    private static String userUrl(String changedBy) {
        if (String.isBlank(changedBy) || (changedBy.length() != 15 && changedBy.length() != 18)) {
            return null;
        }
        return '/' + changedBy;
    }

    private static String displayOld(Custom_Field_History_Archive__b row) {
        return displaySide(
            row.Field_Type__c,
            row.Old_Long_Text_Value__c,
            row.Old_Text_Value__c,
            row.Old_Picklist_Value__c,
            row.Old_Reference_Value__c,
            row.Old_Currency_Value__c,
            row.Old_Number_Value__c,
            row.Old_Date_Value__c,
            row.Old_DateTime_Value__c,
            row.Old_Boolean_Value__c,
            row.Operation__c == 'Create' || row.Operation__c == 'Undelete'
        );
    }

    private static String displayNew(Custom_Field_History_Archive__b row) {
        if (String.isNotBlank(row.Batch_Run_Details__c)
            && row.Field_Name__c == ARCHIVE_JOB_FIELD) {
            return row.Batch_Run_Details__c;
        }
        return displaySide(
            row.Field_Type__c,
            row.New_Long_Text_Value__c,
            row.New_Text_Value__c,
            row.New_Picklist_Value__c,
            row.New_Reference_Value__c,
            row.New_Currency_Value__c,
            row.New_Number_Value__c,
            row.New_Date_Value__c,
            row.New_DateTime_Value__c,
            row.New_Boolean_Value__c,
            row.Operation__c == 'Delete'
        );
    }

    private static String displaySide(
        String fieldType,
        String longText,
        String text,
        String picklist,
        String reference,
        Decimal currencyValue,
        Decimal numberValue,
        Datetime dateValue,
        Datetime dateTimeValue,
        String booleanValue,
        Boolean hideBoolean
    ) {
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
        if (!hideBoolean && String.isNotBlank(booleanValue) && isBoolean(fieldType)) {
            return booleanValue;
        }
        return null;
    }

    private static Boolean isBoolean(String fieldType) {
        return fieldType != null && fieldType.trim().equalsIgnoreCase('BOOLEAN');
    }

    private class NewestFirst implements Comparator<Custom_Field_History_Archive__b> {
        public Integer compare(Custom_Field_History_Archive__b a, Custom_Field_History_Archive__b b) {
            Long aTime = a.Change_Timestamp__c == null ? 0 : a.Change_Timestamp__c.getTime();
            Long bTime = b.Change_Timestamp__c == null ? 0 : b.Change_Timestamp__c.getTime();
            if (aTime != bTime) {
                return aTime > bTime ? -1 : 1;
            }
            String aRecord = a.Record_Id__c == null ? '' : a.Record_Id__c;
            String bRecord = b.Record_Id__c == null ? '' : b.Record_Id__c;
            Integer byRecord = aRecord.compareTo(bRecord);
            if (byRecord != 0) {
                return byRecord;
            }
            String aField = a.Field_Name__c == null ? '' : a.Field_Name__c;
            String bField = b.Field_Name__c == null ? '' : b.Field_Name__c;
            return aField.compareTo(bField);
        }
    }

    private static Integer parseSkip(String cursor) {
        if (String.isBlank(cursor)) {
            return 0;
        }
        try {
            Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(cursor);
            Object skip = raw.get('skip');
            if (skip == null) {
                return 0;
            }
            return Integer.valueOf(String.valueOf(skip));
        } catch (Exception e) {
            return 0;
        }
    }

    private static Integer normalizePageSize(Integer pageSize) {
        if (pageSize == null || pageSize <= 0) {
            return DEFAULT_PAGE_SIZE;
        }
        return Math.min(pageSize, MAX_PAGE_SIZE);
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

    private static AuraHandledException newAura(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}
