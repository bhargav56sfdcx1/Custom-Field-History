import { LightningElement, track, wire } from 'lwc';
import getConfiguredObjects from '@salesforce/apex/FieldHistoryConfigController.getConfiguredObjects';
import getFieldNames from '@salesforce/apex/CustomFieldHistoryController.getFieldNames';
import getAllHistory from '@salesforce/apex/CustomFieldHistoryController.getAllHistory';

const PAGE_SIZE = 50;
const DEBOUNCE_MS = 400;
const MAX_FIELDS = 20;
const OPERATION_OPTIONS = [
    { label: 'All operations', value: '' },
    { label: 'Create', value: 'Create' },
    { label: 'Update', value: 'Update' },
    { label: 'Delete', value: 'Delete' },
    { label: 'Undelete', value: 'Undelete' }
];

const COLUMNS = [
    {
        label: 'Object',
        fieldName: 'objectName',
        type: 'text',
        initialWidth: 140,
        sortable: false
    },
    {
        label: 'Record',
        fieldName: 'recordUrl',
        type: 'url',
        initialWidth: 150,
        typeAttributes: { label: { fieldName: 'recordId' }, target: '_blank' }
    },
    { label: 'Field', fieldName: 'fieldName', type: 'text', initialWidth: 150 },
    { label: 'Type', fieldName: 'fieldType', type: 'text', initialWidth: 120 },
    { label: 'Old Value', fieldName: 'oldValue', type: 'text', wrapText: true },
    { label: 'New Value', fieldName: 'newValue', type: 'text', wrapText: true },
    { label: 'Operation', fieldName: 'operation', type: 'text', initialWidth: 110 },
    {
        label: 'Changed By',
        fieldName: 'changedByUrl',
        type: 'url',
        initialWidth: 150,
        typeAttributes: { label: { fieldName: 'changedByName' }, target: '_self' }
    },
    {
        label: 'Date',
        fieldName: 'changeTimestamp',
        type: 'date',
        initialWidth: 170,
        typeAttributes: {
            year: 'numeric',
            month: 'short',
            day: '2-digit',
            hour: '2-digit',
            minute: '2-digit'
        }
    }
];

export default class FieldHistoryExplorer extends LightningElement {
    columns = COLUMNS;
    operationOptions = OPERATION_OPTIONS;

    @track rows = [];
    @track objectOptions = [];
    @track fieldOptions = [];
    @track selectedFields = [];

    // Filter state
    objectName = '';
    operation = '';
    userSearch = '';
    startDate = null;
    endDate = null;

    totalCount = 0;
    cursor = null;
    hasMore = false;
    isLoading = false;
    error;

    _debounce;

    connectedCallback() {
        this.loadPage(true);
    }

    @wire(getConfiguredObjects)
    wiredObjectNames({ data, error }) {
        if (data) {
            this.objectOptions = [
                { label: 'All objects', value: '' },
                ...data.map((option) => ({ label: option.label, value: option.value }))
            ];
        } else if (error) {
            this.error = this.reduceError(error);
        }
    }

    // ----- Getters ------------------------------------------------------
    get hasRows() {
        return this.rows.length > 0;
    }

    get isEmpty() {
        return !this.isLoading && this.rows.length === 0 && !this.error;
    }

    get countLabel() {
        if (!this.totalCount) {
            return '';
        }
        return `Showing ${this.rows.length} of ${this.totalCount}`;
    }

    get fieldSelectDisabled() {
        return !this.objectName;
    }

    // ----- Filter handlers ---------------------------------------------
    handleObjectChange(event) {
        this.objectName = event.detail.value;
        this.selectedFields = [];
        this.fieldOptions = [];
        this.applyFilters();
        this.loadFieldNames();
    }

    handleOperationChange(event) {
        this.operation = event.detail.value;
        this.applyFilters();
    }

    handleFieldChange(event) {
        const selected = event.detail.value || [];
        this.selectedFields = selected.slice(0, MAX_FIELDS);
        this.applyFilters();
    }

    handleUserChange(event) {
        this.userSearch = event.target.value;
        this.debouncedApply();
    }

    handleStartDateChange(event) {
        this.startDate = event.target.value;
        this.applyFilters();
    }

    handleEndDateChange(event) {
        this.endDate = event.target.value;
        this.applyFilters();
    }

    handleReset() {
        this.objectName = '';
        this.operation = '';
        this.selectedFields = [];
        this.fieldOptions = [];
        this.userSearch = '';
        this.startDate = null;
        this.endDate = null;
        this.applyFilters();
    }

    debouncedApply() {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        clearTimeout(this._debounce);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._debounce = setTimeout(() => this.applyFilters(), DEBOUNCE_MS);
    }

    applyFilters() {
        this.rows = [];
        this.cursor = null;
        this.hasMore = false;
        this.totalCount = 0;
        this.loadPage(true);
    }

    // ----- Data loading -------------------------------------------------
    async loadPage(isFirst) {
        if (this.isLoading) {
            return;
        }
        this.isLoading = true;
        this.error = undefined;
        try {
            const page = await getAllHistory({
                filters: {
                    objectName: this.objectName,
                    fieldNames: this.selectedFields,
                    operation: this.operation,
                    userSearch: this.userSearch,
                    startDate: this.startDate,
                    endDate: this.endDate
                },
                pageSize: PAGE_SIZE,
                cursor: isFirst ? null : this.cursor
            });
            this.rows = isFirst ? page.rows : [...this.rows, ...page.rows];
            this.hasMore = page.hasMore;
            this.cursor = page.endCursor;
            if (page.totalCount !== null && page.totalCount !== undefined) {
                this.totalCount = page.totalCount;
            }
        } catch (e) {
            this.error = this.reduceError(e);
        } finally {
            this.isLoading = false;
        }
    }

    handleLoadMore(event) {
        const target = event.target;
        if (!this.hasMore || this.isLoading) {
            if (target) {
                target.enableInfiniteLoading = this.hasMore;
            }
            return;
        }
        if (target) {
            target.isLoading = true;
        }
        this.loadPage(false).then(() => {
            if (target) {
                target.isLoading = false;
                target.enableInfiniteLoading = this.hasMore;
            }
        });
    }

    async loadFieldNames() {
        if (!this.objectName) {
            return;
        }
        const objectName = this.objectName;
        try {
            const names = await getFieldNames({ objectApiName: objectName });
            if (this.objectName !== objectName) {
                return;
            }
            this.fieldOptions = (names || []).map((name) => ({ label: name, value: name }));
        } catch (e) {
            this.error = this.reduceError(e);
        }
    }

    handleRefresh() {
        this.applyFilters();
    }

    reduceError(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Unknown error';
    }
}
