import { LightningElement, api, track } from 'lwc';
import getRecordHistory from '@salesforce/apex/CustomFieldHistoryController.getRecordHistory';

const PAGE_SIZE = 50;

const COLUMNS = [
    { label: 'Field', fieldName: 'fieldName', type: 'text', initialWidth: 160 },
    { label: 'Type', fieldName: 'fieldType', type: 'text', initialWidth: 120 },
    { label: 'Old Value', fieldName: 'oldValue', type: 'text', wrapText: true },
    { label: 'New Value', fieldName: 'newValue', type: 'text', wrapText: true },
    { label: 'Operation', fieldName: 'operation', type: 'text', initialWidth: 110 },
    {
        label: 'Changed By',
        fieldName: 'changedByUrl',
        type: 'url',
        initialWidth: 160,
        typeAttributes: { label: { fieldName: 'changedByName' }, target: '_self' }
    },
    {
        label: 'Date',
        fieldName: 'changeTimestamp',
        type: 'date',
        initialWidth: 180,
        typeAttributes: {
            year: 'numeric',
            month: 'short',
            day: '2-digit',
            hour: '2-digit',
            minute: '2-digit'
        }
    }
];

export default class RecordFieldHistory extends LightningElement {
    _recordId;
    columns = COLUMNS;

    @track rows = [];
    totalCount = 0;
    cursor = null;
    hasMore = false;
    isLoading = false;
    error;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value) {
            this.reset();
            this.loadPage();
        }
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    get isEmpty() {
        return !this.isLoading && this.rows.length === 0 && !this.error;
    }

    get cardTitle() {
        const suffix = this.totalCount ? ` (${this.totalCount})` : '';
        return `Field History${suffix}`;
    }

    reset() {
        this.rows = [];
        this.cursor = null;
        this.hasMore = false;
        this.totalCount = 0;
        this.error = undefined;
    }

    async loadPage() {
        if (this.isLoading) {
            return;
        }
        this.isLoading = true;
        try {
            const page = await getRecordHistory({
                recordId: this._recordId,
                pageSize: PAGE_SIZE,
                cursor: this.cursor
            });
            this.rows = [...this.rows, ...page.rows];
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
        this.loadPage().then(() => {
            if (target) {
                target.isLoading = false;
                target.enableInfiniteLoading = this.hasMore;
            }
        });
    }

    handleRefresh() {
        this.reset();
        this.loadPage();
    }

    reduceError(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Unknown error';
    }
}
