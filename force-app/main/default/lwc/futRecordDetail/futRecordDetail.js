/**
 * futRecordDetail
 *
 * Custom Record Detail replacement component for Lightning App Builder.
 *
 * Admin drops this on an Opportunity (or any object) record page in place of
 * the standard "Record Detail" component, targeting pilot users by app/profile.
 *
 * Behaviour:
 *  1. On load: calls RecordDetailController.isUserInPilot() to determine mode.
 *     - Non-pilot users: renders a standard-looking read-only detail.
 *     - Pilot users: masks "candidate hide" fields with Reveal buttons.
 *  2. Tracks which non-candidate fields were visible (View telemetry) via an
 *     IntersectionObserver on the tile elements.
 *  3. On navigation-away / disconnect: flushes buffered View events via
 *     TelemetryController.flushInteractionBatch().
 *  4. In non-pilot mode, all fields show normally (no masking, no telemetry).
 *
 * Exposed properties (Lightning App Builder):
 *  - objectApiName  {String}   Target object (default: from page context)
 *  - sectionTitle   {String}   Override section header (default: "Details")
 */
import { LightningElement, api, track, wire } from 'lwc';
import { CurrentPageReference } from 'lightning/navigation';
import isUserInPilot  from '@salesforce/apex/RecordDetailController.isUserInPilot';
import getRecordFields from '@salesforce/apex/RecordDetailController.getRecordFields';
import flushBatch     from '@salesforce/apex/TelemetryController.flushInteractionBatch';

// Generate a simple UUID for session correlation
function uuidv4() {
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, c => {
        const r = Math.random() * 16 | 0;
        return (c === 'x' ? r : (r & 0x3 | 0x8)).toString(16);
    });
}

export default class FutRecordDetail extends LightningElement {

    // -------------------------------------------------------------------------
    // Public API (App Builder-configurable)
    // -------------------------------------------------------------------------

    @api recordId;
    @api objectApiName = 'Opportunity';
    @api sectionTitle  = 'Details';

    // -------------------------------------------------------------------------
    // Internal state
    // -------------------------------------------------------------------------

    @track isLoading        = true;
    @track inPilotMode      = false;
    @track fieldBundles     = [];
    @track error            = null;

    sessionKey = uuidv4();

    // Queued view events flushed on disconnect
    _viewEventBuffer = [];

    // -------------------------------------------------------------------------
    // Wire: page reference (to react to recordId changes in console apps)
    // -------------------------------------------------------------------------

    @wire(CurrentPageReference)
    wiredPageRef(pageRef) {
        if (pageRef && pageRef.attributes && pageRef.attributes.recordId) {
            // recordId may already be set by @api; this handles console navigation
            this.loadData();
        }
    }

    // -------------------------------------------------------------------------
    // Lifecycle
    // -------------------------------------------------------------------------

    connectedCallback() {
        this.loadData();
    }

    disconnectedCallback() {
        this.flushViewBuffer();
    }

    // -------------------------------------------------------------------------
    // Data loading
    // -------------------------------------------------------------------------

    async loadData() {
        if (!this.recordId || !this.objectApiName) return;

        this.isLoading = true;
        this.error     = null;

        try {
            // Run pilot check and field load in parallel
            const [pilotResult, fields] = await Promise.all([
                isUserInPilot({ objectApiName: this.objectApiName }),
                getRecordFields({ recordId: this.recordId, objectApiName: this.objectApiName })
            ]);

            this.inPilotMode = pilotResult;
            // Enrich each bundle with objectApiName for telemetry
            this.fieldBundles = fields.map(f => ({
                ...f,
                objectApiName: this.objectApiName
            }));
        } catch (err) {
            this.error = err.body ? err.body.message : String(err);
        } finally {
            this.isLoading = false;
        }
    }

    // -------------------------------------------------------------------------
    // Computed getters
    // -------------------------------------------------------------------------

    get hasFields() {
        return this.fieldBundles && this.fieldBundles.length > 0;
    }

    get candidateFields() {
        return this.fieldBundles.filter(f => f.isCandidateHide);
    }

    get standardFields() {
        return this.fieldBundles.filter(f => !f.isCandidateHide);
    }

    get pilotBannerVisible() {
        return this.inPilotMode;
    }

    get pilotBannerText() {
        const count = this.candidateFields.length;
        return count === 1
            ? '1 field is being evaluated for removal. Click Reveal to view it.'
            : `${count} fields are being evaluated for removal. Click Reveal to view them.`;
    }

    // -------------------------------------------------------------------------
    // View telemetry (non-candidate fields visible in viewport)
    // -------------------------------------------------------------------------

    handleFieldRevealed(event) {
        // Re-emitted from futFieldTile; no additional work needed at this level
        // (futFieldTile already logged it directly)
        const { fieldApiName } = event.detail;
        console.info('[FUT] Field revealed:', fieldApiName);
    }

    queueViewEvent(fieldConfigId) {
        this._viewEventBuffer.push({
            fieldConfigId,
            recordId:        this.recordId,
            objectApiName:   this.objectApiName,
            interactionType: 'View',
            timeVisibleSecs: 0,
            sessionKey:      this.sessionKey
        });
    }

    async flushViewBuffer() {
        if (!this._viewEventBuffer.length) return;
        const events = this._viewEventBuffer.splice(0);
        try {
            await flushBatch({ eventsJson: JSON.stringify(events) });
        } catch (err) {
            console.warn('[FUT] Failed to flush view buffer:', err);
        }
    }

    // -------------------------------------------------------------------------
    // Edit: open standard edit modal
    // -------------------------------------------------------------------------

    handleEdit() {
        // Navigate to standard edit page — preserves all native edit features,
        // validation rules, and automation without any custom implementation risk.
        const editUrl = `/lightning/r/${this.objectApiName}/${this.recordId}/edit`;
        window.location.href = editUrl;
    }
}
