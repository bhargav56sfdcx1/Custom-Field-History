/**
 * Serializable DTO representing all tracked field changes for ONE record.
 *
 * A list of these is packed into the Changes__c payload of a single
 * Field_History_Event__e that covers the entire trigger batch, and deserialized
 * by FieldHistoryEventProcessor to fan out into Custom_Field_History__c rows.
 * The short property names keep the JSON payload compact.
 */
public class FieldHistoryRecordChange {
    public String r;                         // record id
    public List<FieldHistoryChange> c;       // field changes on this record

    public FieldHistoryRecordChange() {
        this.c = new List<FieldHistoryChange>();
    }

    public FieldHistoryRecordChange(Id recordId, List<FieldHistoryChange> changes) {
        this.r = recordId;
        this.c = changes;
    }
}
