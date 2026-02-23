/**
 * futFieldTile
 *
 * Renders a single field label + value pair within the custom Record Detail.
 *
 * Props:
 *   fieldConfig   {Object}  FieldBundle from RecordDetailController
 *   inPilotMode   {Boolean} Whether the current user is in the telemetry pilot
 *   sessionKey    {String}  UUID for this page session (for telemetry grouping)
 *   recordId      {String}  Current record's Salesforce ID
 *
 * Behaviour:
 *   - If isCandidateHide && inPilotMode → shows "••••••" + Reveal button
 *   - Reveal click → shows real value + emits fieldrevealed event + logs telemetry
 *   - "Reveal for 10 min" option → auto-re-masks after 10 minutes
 *   - On unmount → logs accumulated view time if field was revealed
 *
 * Events emitted:
 *   fieldrevealed  { fieldConfigId, fieldApiName }
 *   fieldcopied    { fieldConfigId, fieldApiName }
 */
import { LightningElement, api, track } from 'lwc';
import logInteraction from '@salesforce/apex/TelemetryController.logInteraction';

const REVEAL_DURATION_MS = 10 * 60 * 1000; // 10 minutes

export default class FutFieldTile extends LightningElement {

    @api fieldConfig;
    @api inPilotMode = false;
    @api sessionKey  = '';
    @api recordId    = '';

    @track isRevealed   = false;
    @track revealTimer  = null;
    @track revealStart  = null;

    // -------------------------------------------------------------------------
    // Computed display properties
    // -------------------------------------------------------------------------

    get isMasked() {
        return this.inPilotMode
            && this.fieldConfig
            && this.fieldConfig.isCandidateHide
            && !this.isRevealed;
    }

    get displayValue() {
        if (!this.fieldConfig) return '';
        if (this.isMasked)     return '••••••';
        if (!this.fieldConfig.isAccessible) return '— (no access) —';
        return this.fieldConfig.value || '—';
    }

    get fieldLabel() {
        return this.fieldConfig ? this.fieldConfig.fieldLabel : '';
    }

    get containerClass() {
        const base = 'fut-field-tile';
        if (this.isMasked)  return base + ' fut-field-tile--masked';
        if (this.inPilotMode && this.fieldConfig && this.fieldConfig.isCandidateHide) {
            return base + ' fut-field-tile--revealed';
        }
        return base;
    }

    get valueClass() {
        return this.isMasked ? 'fut-field-value fut-field-value--masked' : 'fut-field-value';
    }

    get showRevealButton() {
        return this.isMasked;
    }

    get showCopyButton() {
        return !this.isMasked
            && this.fieldConfig
            && this.fieldConfig.isAccessible
            && this.fieldConfig.value;
    }

    get revealedBadgeLabel() {
        return this.isRevealed ? 'Revealed' : '';
    }

    // -------------------------------------------------------------------------
    // Reveal interaction
    // -------------------------------------------------------------------------

    handleReveal(event) {
        event.stopPropagation();
        this.isRevealed  = true;
        this.revealStart = Date.now();

        // Schedule auto re-mask
        this.clearRevealTimer();
        this.revealTimer = setTimeout(() => {
            this.reMask();
        }, REVEAL_DURATION_MS);

        // Log to server
        this.logTelemetry('Reveal', 0);

        // Notify parent
        this.dispatchEvent(new CustomEvent('fieldrevealed', {
            bubbles: true,
            detail: {
                fieldConfigId: this.fieldConfig.fieldConfigId,
                fieldApiName:  this.fieldConfig.fieldApiName
            }
        }));
    }

    handleReMask() {
        this.reMask();
    }

    reMask() {
        if (this.isRevealed) {
            const secsVisible = this.revealStart
                ? Math.round((Date.now() - this.revealStart) / 1000)
                : 0;
            // Log the total time the field was visible
            this.logTelemetry('Reveal', secsVisible);
        }
        this.isRevealed  = false;
        this.revealStart = null;
        this.clearRevealTimer();
    }

    clearRevealTimer() {
        if (this.revealTimer) {
            clearTimeout(this.revealTimer);
            this.revealTimer = null;
        }
    }

    // -------------------------------------------------------------------------
    // Copy interaction
    // -------------------------------------------------------------------------

    handleCopy(event) {
        event.stopPropagation();
        const value = this.fieldConfig ? this.fieldConfig.value : '';
        if (navigator.clipboard && value) {
            navigator.clipboard.writeText(value).then(() => {
                this.logTelemetry('Copy', 0);
                this.dispatchEvent(new CustomEvent('fieldcopied', {
                    bubbles: true,
                    detail: {
                        fieldConfigId: this.fieldConfig.fieldConfigId,
                        fieldApiName:  this.fieldConfig.fieldApiName
                    }
                }));
            }).catch(() => {
                // Clipboard write failed silently — do not block UX
            });
        }
    }

    // -------------------------------------------------------------------------
    // Telemetry
    // -------------------------------------------------------------------------

    logTelemetry(interactionType, timeVisibleSecs) {
        if (!this.fieldConfig || !this.fieldConfig.isTrackingActive) return;

        logInteraction({
            fieldConfigId:    this.fieldConfig.fieldConfigId,
            recordId:         this.recordId,
            objectApiName:    this.fieldConfig.objectApiName || '',
            interactionType,
            timeVisibleSecs,
            sessionKey:       this.sessionKey
        }).catch(err => {
            // Non-fatal: telemetry write failure should never break the UI
            console.warn('[FUT] Failed to log interaction:', err);
        });
    }

    // -------------------------------------------------------------------------
    // Lifecycle
    // -------------------------------------------------------------------------

    disconnectedCallback() {
        // If the user navigates away while a field is revealed, log the duration
        if (this.isRevealed && this.revealStart) {
            const secsVisible = Math.round((Date.now() - this.revealStart) / 1000);
            this.logTelemetry('Reveal', secsVisible);
        }
        this.clearRevealTimer();
    }
}
