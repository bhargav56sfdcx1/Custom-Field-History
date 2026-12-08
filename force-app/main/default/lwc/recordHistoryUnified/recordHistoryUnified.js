import { LightningElement, api, track } from 'lwc';
import getUnifiedHistory from '@salesforce/apex/RecordHistoryUnifiedController.getUnifiedHistory';

const PAGE_SIZE = 50;
const DEBOUNCE_MS = 400;
const OPERATION_OPTIONS = [
    { label: 'All operations', value: '' },
    { label: 'Create', value: 'Create' },
    { label: 'Update', value: 'Update' },
    { label: 'Delete', value: 'Delete' },
    { label: 'Undelete', value: 'Undelete' }
];

const COLUMNS = [
    { label: 'Source', fieldName: 'source', type: 'text', initialWidth: 160, sortable: true },
    { label: 'Field', fieldName: 'fieldName', type: 'text', initialWidth: 150, sortable: true },
    { label: 'Type', fieldName: 'fieldType', type: 'text', initialWidth: 110 },
    { label: 'Old Value', fieldName: 'oldValue', type: 'text', wrapText: true, sortable: true },
    { label: 'New Value', fieldName: 'newValue', type: 'text', wrapText: true, sortable: true },
    { label: 'Operation', fieldName: 'operation', type: 'text', initialWidth: 110, sortable: true },
    {
        label: 'Changed By',
        fieldName: 'changedByUrl',
        type: 'url',
        initialWidth: 160,
        sortable: true,
        typeAttributes: { label: { fieldName: 'changedByName' }, target: '_self' }
    },
    {
        label: 'Date',
        fieldName: 'changeTimestamp',
        type: 'date',
        initialWidth: 180,
        sortable: true,
        typeAttributes: {
            year: 'numeric',
            month: 'short',
            day: '2-digit',
            hour: '2-digit',
            minute: '2-digit'
        }
    }
];

export default class RecordHistoryUnified extends LightningElement {
    _recordId;
    _objectApiName;
    columns = COLUMNS;
    operationOptions = OPERATION_OPTIONS;

    @track rows = [];

    operation = '';
    userSearch = '';
    startDate = null;
    endDate = null;
    sortField = 'changeTimestamp';
    sortDirection = 'desc';

    totalCount = 0;
    truncated = false;
    cursor = null;
    hasMore = false;
    isLoading = false;
    error;

    _debounce;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value) {
            this.resetRows();
            this.loadPage();
        }
    }

    @api
    get objectApiName() {
        return this._objectApiName;
    }
    set objectApiName(value) {
        const changed = value !== this._objectApiName;
        this._objectApiName = value;
        if (changed && value && this._recordId) {
            this.resetRows();
            this.loadPage();
        }
    }

    get showSpinner() {
        return this.isLoading && this.rows.length === 0;
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    get isEmpty() {
        return !this.isLoading && this.rows.length === 0 && !this.error;
    }

    get tableSortField() {
        return this.sortField === 'changedByName' ? 'changedByUrl' : this.sortField;
    }

    get countLabel() {
        const noun = this.totalCount === 1 ? 'change' : 'changes';
        const cap = this.truncated ? ' (first 500 from each source)' : '';
        return `${this.totalCount} ${noun}${cap}`;
    }

    handleOperationChange(event) {
        this.operation = event.detail.value;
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

    handleSort(event) {
        const fieldName = event.detail.fieldName;
        this.sortField = fieldName === 'changedByUrl' ? 'changedByName' : fieldName;
        this.sortDirection = event.detail.sortDirection;
        this.applyFilters();
    }

    handleReset() {
        this.operation = '';
        this.userSearch = '';
        this.startDate = null;
        this.endDate = null;
        this.sortField = 'changeTimestamp';
        this.sortDirection = 'desc';
        this.applyFilters();
    }

    handleRefresh() {
        this.applyFilters();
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
        this.loadPage().then(() => {
            if (target) {
                target.isLoading = false;
                target.enableInfiniteLoading = this.hasMore;
            }
        });
    }

    applyFilters() {
        window.clearTimeout(this._debounce);
        this.resetRows();
        this.loadPage();
    }

    debouncedApply() {
        window.clearTimeout(this._debounce);
        this._debounce = window.setTimeout(() => this.applyFilters(), DEBOUNCE_MS);
    }

    resetRows() {
        this.rows = [];
        this.cursor = null;
        this.hasMore = false;
        this.totalCount = 0;
        this.truncated = false;
        this.error = undefined;
    }

    async loadPage() {
        if (!this._recordId) {
            return;
        }
        const request = (this._request || 0) + 1;
        this._request = request;
        this.isLoading = true;
        try {
            const page = await getUnifiedHistory({
                recordId: this._recordId,
                objectApiName: this._objectApiName,
                filters: {
                    operation: this.operation,
                    userSearch: this.userSearch,
                    startDate: this.startDate,
                    endDate: this.endDate,
                    sortField: this.sortField,
                    sortDirection: this.sortDirection
                },
                pageSize: PAGE_SIZE,
                cursor: this.cursor
            });
            if (request !== this._request) {
                return;
            }
            this.rows = [...this.rows, ...(page.rows || [])];
            this.hasMore = page.hasMore;
            this.cursor = page.endCursor;
            this.truncated = page.truncated;
            if (page.totalCount !== null && page.totalCount !== undefined) {
                this.totalCount = page.totalCount;
            }
        } catch (e) {
            if (request === this._request) {
                this.error = this.reduceError(e);
            }
        } finally {
            if (request === this._request) {
                this.isLoading = false;
            }
        }
    }

    reduceError(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((item) => item.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Unknown error';
    }
}
