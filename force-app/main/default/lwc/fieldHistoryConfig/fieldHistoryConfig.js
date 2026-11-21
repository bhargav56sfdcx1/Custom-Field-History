import { LightningElement, track, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import getTrackableObjects from '@salesforce/apex/FieldHistoryConfigController.getTrackableObjects';
import getObjectFields from '@salesforce/apex/FieldHistoryConfigController.getObjectFields';
import getExistingConfigs from '@salesforce/apex/FieldHistoryConfigController.getExistingConfigs';
import saveConfigs from '@salesforce/apex/FieldHistoryConfigController.saveConfigs';

const COLUMNS = [
    { label: 'Object', fieldName: 'objectApiName', type: 'text', sortable: true },
    { label: 'Field', fieldName: 'fieldApiName', type: 'text', sortable: true },
    { label: 'Create', fieldName: 'trackOnCreate', type: 'boolean', editable: true, initialWidth: 90 },
    { label: 'Update', fieldName: 'trackOnUpdate', type: 'boolean', editable: true, initialWidth: 90 },
    { label: 'Delete', fieldName: 'trackOnDelete', type: 'boolean', editable: true, initialWidth: 90 },
    { label: 'Undelete', fieldName: 'trackOnUndelete', type: 'boolean', editable: true, initialWidth: 100 },
    { label: 'Active', fieldName: 'active', type: 'boolean', editable: true, initialWidth: 90 },
    {
        type: 'action',
        typeAttributes: {
            rowActions: [
                { label: 'Deactivate', name: 'deactivate' },
                { label: 'Activate', name: 'activate' }
            ]
        }
    }
];

export default class FieldHistoryConfig extends LightningElement {
    columns = COLUMNS;

    @track objectOptions = [];
    @track fieldOptions = [];
    @track configRows = [];

    selectedObject = '';
    selectedField = '';
    newTrackCreate = true;
    newTrackUpdate = true;
    newTrackDelete = true;
    newTrackUndelete = true;

    draftValues = [];
    isLoading = false;
    isSaving = false;

    wiredConfigResult;

    // ----- Wires -------------------------------------------------------
    @wire(getTrackableObjects)
    wiredObjects({ data, error }) {
        if (data) {
            this.objectOptions = data;
        } else if (error) {
            this.showToast('Error loading objects', this.reduceError(error), 'error');
        }
    }

    @wire(getExistingConfigs)
    wiredConfigs(result) {
        this.wiredConfigResult = result;
        if (result.data) {
            this.configRows = result.data.map((row) => ({ ...row, id: row.developerName }));
        } else if (result.error) {
            this.showToast('Error loading configuration', this.reduceError(result.error), 'error');
        }
    }

    // ----- Getters -----------------------------------------------------
    get hasRows() {
        return this.configRows && this.configRows.length > 0;
    }

    get isAddDisabled() {
        return !this.selectedObject || !this.selectedField;
    }

    get fieldSelectDisabled() {
        return !this.selectedObject || this.fieldOptions.length === 0;
    }

    // ----- Handlers ----------------------------------------------------
    async handleObjectChange(event) {
        this.selectedObject = event.detail.value;
        this.selectedField = '';
        this.fieldOptions = [];
        if (!this.selectedObject) {
            return;
        }
        this.isLoading = true;
        try {
            const fields = await getObjectFields({ objectApiName: this.selectedObject });
            this.fieldOptions = fields;
        } catch (error) {
            this.showToast('Error loading fields', this.reduceError(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    handleFieldChange(event) {
        this.selectedField = event.detail.value;
    }

    handleCreateToggle(event) {
        this.newTrackCreate = event.target.checked;
    }
    handleUpdateToggle(event) {
        this.newTrackUpdate = event.target.checked;
    }
    handleDeleteToggle(event) {
        this.newTrackDelete = event.target.checked;
    }
    handleUndeleteToggle(event) {
        this.newTrackUndelete = event.target.checked;
    }

    handleAddRow() {
        if (this.isAddDisabled) {
            return;
        }
        const exists = this.configRows.some(
            (r) =>
                r.objectApiName === this.selectedObject &&
                r.fieldApiName === this.selectedField
        );
        if (exists) {
            this.showToast(
                'Already added',
                `${this.selectedObject}.${this.selectedField} is already in the list. Edit it inline instead.`,
                'warning'
            );
            return;
        }
        const newRow = {
            id: `${this.selectedObject}_${this.selectedField}_new`,
            developerName: '',
            masterLabel: `${this.selectedObject} ${this.selectedField}`,
            objectApiName: this.selectedObject,
            fieldApiName: this.selectedField,
            trackOnCreate: this.newTrackCreate,
            trackOnUpdate: this.newTrackUpdate,
            trackOnDelete: this.newTrackDelete,
            trackOnUndelete: this.newTrackUndelete,
            active: true
        };
        this.configRows = [...this.configRows, newRow];
        this.resetAddForm();
    }

    handleCellChange(event) {
        // Track inline edits; merged into rows on save.
        const changes = event.detail.draftValues;
        const map = new Map(this.draftValues.map((d) => [d.id, d]));
        changes.forEach((c) => {
            map.set(c.id, { ...map.get(c.id), ...c });
        });
        this.draftValues = Array.from(map.values());
    }

    handleRowAction(event) {
        const actionName = event.detail.action.name;
        const row = event.detail.row;
        const active = actionName === 'activate';
        this.configRows = this.configRows.map((r) =>
            r.id === row.id ? { ...r, active } : r
        );
    }

    async handleSave(event) {
        // Merge drafts coming from the datatable inline "Save" event, if any.
        const eventDrafts = event?.detail?.draftValues;
        if (Array.isArray(eventDrafts) && eventDrafts.length) {
            const map = new Map(this.draftValues.map((d) => [d.id, d]));
            eventDrafts.forEach((c) => map.set(c.id, { ...map.get(c.id), ...c }));
            this.draftValues = Array.from(map.values());
        }
        const merged = this.applyDrafts();
        this.isSaving = true;
        try {
            await saveConfigs({ configsJson: JSON.stringify(merged) });
            this.showToast(
                'Configuration submitted',
                'Your field history configuration is being deployed. It may take up to a minute to take effect.',
                'success'
            );
            this.draftValues = [];
            // Give the metadata deployment a moment, then refresh.
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            setTimeout(() => refreshApex(this.wiredConfigResult), 4000);
        } catch (error) {
            this.showToast('Save failed', this.reduceError(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    handleRefresh() {
        refreshApex(this.wiredConfigResult);
    }

    // ----- Helpers -----------------------------------------------------
    applyDrafts() {
        const draftMap = new Map(this.draftValues.map((d) => [d.id, d]));
        const merged = this.configRows.map((row) => {
            const draft = draftMap.get(row.id);
            return draft ? { ...row, ...draft } : { ...row };
        });
        // Strip UI-only fields before sending to Apex.
        return merged.map((r) => ({
            developerName: r.developerName,
            masterLabel: r.masterLabel,
            objectApiName: r.objectApiName,
            fieldApiName: r.fieldApiName,
            trackOnCreate: r.trackOnCreate,
            trackOnUpdate: r.trackOnUpdate,
            trackOnDelete: r.trackOnDelete,
            trackOnUndelete: r.trackOnUndelete,
            active: r.active
        }));
    }

    resetAddForm() {
        this.selectedField = '';
        this.newTrackCreate = true;
        this.newTrackUpdate = true;
        this.newTrackDelete = true;
        this.newTrackUndelete = true;
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    reduceError(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Unknown error';
    }
}
