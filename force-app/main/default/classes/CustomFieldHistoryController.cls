/**
 * Read API for the Custom Field History LWCs.
 *
 * Serves two views:
 *   - getRecordHistory: history for a single record (record-page component)
 *   - getAllHistory:    org-wide history with object / field / user / date filters
 *
 * Large-volume strategy (Custom_Field_History__c can easily hold millions of rows):
 *   - KEYSET (cursor) pagination on (Change_Timestamp__c DESC, Id DESC) instead of
 *     OFFSET, so paging never hits the SOQL OFFSET 2000 cap and stays fast at depth.
 *   - Only a single page (default 50, max 200) of rows is ever returned, so we never
 *     approach the 50,000-row query limit or blow the Apex heap.
 *   - The total count is computed once (first page only) via Database.countQuery.
 *   - All dynamic filters use bound variables, so the query is injection-safe.
 */
public with sharing class CustomFieldHistoryController {

    private static final Integer DEFAULT_PAGE_SIZE = 50;
    private static final Integer MAX_PAGE_SIZE = 200;
    /** Caps the field-name IN list so one request cannot scan an unbounded set of values. */
    private static final Integer MAX_FIELD_FILTERS = 20;

    // ---------------------------------------------------------------------
    // DTOs
    // ---------------------------------------------------------------------
    public class HistoryRow {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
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
        /** Total rows matching the filters. Populated on the first page only (null afterwards). */
        @AuraEnabled public Integer totalCount;
        /** Opaque cursor to pass back in for the next page. Null when there are no more rows. */
        @AuraEnabled public String endCursor;
        @AuraEnabled public Boolean hasMore = false;
    }

    public class Filters {
        @AuraEnabled public String objectName { get; set; }
        @AuraEnabled public List<String> fieldNames { get; set; }
        @AuraEnabled public String operation { get; set; }
        @AuraEnabled public String userSearch { get; set; }
        @AuraEnabled public String startDate { get; set; }
        @AuraEnabled public String endDate { get; set; }
    }

    // ---------------------------------------------------------------------
    // Public entry points
    // ---------------------------------------------------------------------

    /** Distinct object names that actually have history, for the filter dropdown. */
    @AuraEnabled(cacheable=true)
    public static List<String> getObjectNames() {
        List<String> names = new List<String>();
        for (AggregateResult ar : [
            SELECT Object_Name__c oname
            FROM Custom_Field_History__c
            WHERE Object_Name__c != null
            GROUP BY Object_Name__c
            ORDER BY Object_Name__c
            LIMIT 1000
        ]) {
            names.add((String) ar.get('oname'));
        }
        return names;
    }

    /**
     * Field names for the explorer's multi-select. Prefers the small custom-metadata
     * config for that object. Falls back to a capped aggregate on history only when
     * the object has no config, and never scans history until an object is chosen.
     */
    @AuraEnabled(cacheable=true)
    public static List<String> getFieldNames(String objectApiName) {
        if (String.isBlank(objectApiName)) {
            return new List<String>();
        }
        Set<String> names = new Set<String>();
        for (Field_History_Config__mdt cfg : [
            SELECT Field_API_Name__c
            FROM Field_History_Config__mdt
            WHERE Object_API_Name__c = :objectApiName
            AND Active__c = true
            AND Field_API_Name__c != null
            AND Field_API_Name__c != '*'
            ORDER BY Field_API_Name__c
            LIMIT 200
        ]) {
            addFieldName(names, cfg.Field_API_Name__c);
        }
        if (names.isEmpty()) {
            for (AggregateResult ar : [
                SELECT Field_Name__c fname
                FROM Custom_Field_History__c
                WHERE Object_Name__c = :objectApiName
                AND Field_Name__c != null
                GROUP BY Field_Name__c
                ORDER BY Field_Name__c
                LIMIT 100
            ]) {
                addFieldName(names, (String) ar.get('fname'));
            }
        }
        List<String> sorted = new List<String>(names);
        sorted.sort();
        return sorted;
    }

    /** History for a single record (used by the record-page component). */
    @AuraEnabled
    public static HistoryPage getRecordHistory(String recordId, Integer pageSize, String cursor) {
        if (String.isBlank(recordId)) {
            throw newAura('A record id is required.');
        }
        return runQuery(recordId, new Filters(), pageSize, cursor);
    }

    /** Org-wide history with optional object / user / date filters (tab component). */
    @AuraEnabled
    public static HistoryPage getAllHistory(Filters filters, Integer pageSize, String cursor) {
        return runQuery(null, filters == null ? new Filters() : filters, pageSize, cursor);
    }

    // ---------------------------------------------------------------------
    // Query engine
    // ---------------------------------------------------------------------
    private static HistoryPage runQuery(String recordId, Filters f, Integer pageSize, String cursor) {
        try {
            Integer lim = normalizePageSize(pageSize);

            // Bind variables referenced by the dynamic SOQL below.
            String objectName = String.isBlank(f.objectName) ? null : f.objectName;
            List<String> fieldNames = normalizeFieldNames(f.fieldNames);
            String operation = normalizeOperation(f.operation);
            String userLike = String.isBlank(f.userSearch) ? null : '%' + f.userSearch.trim() + '%';
            Datetime startDt = parseStart(f.startDate);
            Datetime endDt = parseEnd(f.endDate);

            Datetime cursorTs;
            Id cursorId;
            if (String.isNotBlank(cursor)) {
                Map<String, Object> c = (Map<String, Object>) JSON.deserializeUntyped(cursor);
                cursorTs = Datetime.newInstance((Long) c.get('ts'));
                cursorId = (Id) (String) c.get('id');
            }

            List<String> clauses = new List<String>();
            if (String.isNotBlank(recordId)) {
                clauses.add('Record_Id__c = :recordId');
            }
            if (objectName != null) {
                clauses.add('Object_Name__c = :objectName');
            }
            if (!fieldNames.isEmpty()) {
                clauses.add('Field_Name__c IN :fieldNames');
            }
            if (operation != null) {
                clauses.add('Operation__c = :operation');
            }
            if (userLike != null) {
                clauses.add('Changed_By__r.Name LIKE :userLike');
            }
            if (startDt != null) {
                clauses.add('Change_Timestamp__c >= :startDt');
            }
            if (endDt != null) {
                clauses.add('Change_Timestamp__c <= :endDt');
            }
            String whereClause = clauses.isEmpty() ? '' : (' WHERE ' + String.join(clauses, ' AND '));

            // Total count is only needed the first time (no cursor yet).
            Integer totalCount = null;
            if (String.isBlank(cursor)) {
                totalCount = Database.countQuery(
                    'SELECT COUNT() FROM Custom_Field_History__c' + whereClause
                );
            }

            // Keyset predicate is appended after the count so the total ignores the cursor.
            if (cursorTs != null && cursorId != null) {
                clauses.add(
                    '(Change_Timestamp__c < :cursorTs' +
                    ' OR (Change_Timestamp__c = :cursorTs AND Id < :cursorId))'
                );
                whereClause = ' WHERE ' + String.join(clauses, ' AND ');
            }

            Integer fetchLim = lim + 1; // one extra row tells us whether more pages exist
            String soql =
                'SELECT Id, Name, Object_Name__c, Record_Id__c, Field_Name__c, Field_Type__c,' +
                ' Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,' +
                ' Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,' +
                ' Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,' +
                ' Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,' +
                ' Old_Reference_Value__c, New_Reference_Value__c, Operation__c, Changed_By__c,' +
                ' Changed_By__r.Name, Change_Timestamp__c, Transaction_Id__c' +
                ' FROM Custom_Field_History__c' +
                whereClause +
                ' ORDER BY Change_Timestamp__c DESC NULLS LAST, Id DESC' +
                ' LIMIT :fetchLim';

            List<Custom_Field_History__c> records = Database.query(soql);

            HistoryPage page = new HistoryPage();
            page.totalCount = totalCount;
            page.hasMore = records.size() > lim;

            Integer keep = page.hasMore ? lim : records.size();
            for (Integer i = 0; i < keep; i++) {
                page.rows.add(toRow(records[i]));
            }
            if (page.hasMore && !page.rows.isEmpty()) {
                Custom_Field_History__c last = records[keep - 1];
                page.endCursor = JSON.serialize(new Map<String, Object>{
                    'ts' => last.Change_Timestamp__c == null ? 0 : last.Change_Timestamp__c.getTime(),
                    'id' => last.Id
                });
            }
            return page;
        } catch (Exception e) {
            throw newAura(e.getMessage());
        }
    }

    private static HistoryRow toRow(Custom_Field_History__c r) {
        HistoryRow row = new HistoryRow();
        row.id = r.Id;
        row.name = r.Name;
        row.objectName = r.Object_Name__c;
        row.recordId = r.Record_Id__c;
        row.recordUrl = String.isBlank(r.Record_Id__c) ? null : '/' + r.Record_Id__c;
        row.fieldName = r.Field_Name__c;
        row.fieldType = r.Field_Type__c;
        row.oldValue = FieldHistoryValueMapper.displayOld(r);
        row.newValue = FieldHistoryValueMapper.displayNew(r);
        row.operation = r.Operation__c;
        row.changedById = r.Changed_By__c;
        row.changedByName = r.Changed_By__r != null ? r.Changed_By__r.Name : null;
        row.changedByUrl = r.Changed_By__c == null ? null : '/' + r.Changed_By__c;
        row.changeTimestamp = r.Change_Timestamp__c;
        row.transactionId = r.Transaction_Id__c;
        return row;
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------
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

    private static List<String> normalizeFieldNames(List<String> requested) {
        List<String> names = new List<String>();
        if (requested == null || requested.isEmpty()) {
            return names;
        }
        Set<String> seen = new Set<String>();
        for (String name : requested) {
            if (String.isBlank(name)) {
                continue;
            }
            String trimmed = name.trim();
            if (seen.contains(trimmed)) {
                continue;
            }
            seen.add(trimmed);
            names.add(trimmed);
            if (names.size() == MAX_FIELD_FILTERS) {
                break;
            }
        }
        return names;
    }

    /** Platform system fields are omitted from the field filter. */
    private static void addFieldName(Set<String> names, String fieldApiName) {
        if (String.isBlank(fieldApiName) || FieldHistoryConfigProvider.isSystemField(fieldApiName)) {
            return;
        }
        names.add(fieldApiName.trim());
    }

    private static Integer normalizePageSize(Integer pageSize) {
        if (pageSize == null || pageSize <= 0) {
            return DEFAULT_PAGE_SIZE;
        }
        return Math.min(pageSize, MAX_PAGE_SIZE);
    }

    /** Parses an ISO date ('yyyy-MM-dd') to the start of that day. */
    private static Datetime parseStart(String isoDate) {
        Date d = parseDate(isoDate);
        return d == null ? null : Datetime.newInstance(d, Time.newInstance(0, 0, 0, 0));
    }

    /** Parses an ISO date ('yyyy-MM-dd') to the end of that day (inclusive). */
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
