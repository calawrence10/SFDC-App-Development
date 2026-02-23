/**
 * TelemetryController
 *
 * @AuraEnabled controller backing telemetry write calls from LWC components.
 *
 * Thin wrapper around TelemetryService — keeps business logic in the service
 * layer and only exposes the minimum surface to Lightning.
 *
 * Admin dashboard read path lives in TelemetryController as well for
 * convenience (avoids a separate controller class for the dashboard).
 */
public with sharing class TelemetryController {

    // -------------------------------------------------------------------------
    // Write: single interaction
    // -------------------------------------------------------------------------

    /**
     * Records one field interaction event.  Called from futFieldTile.js
     * on reveal or copy, and from futRecordDetail.js on page-view flush.
     *
     * @param fieldConfigId     Id of FUT_Field_Config__c
     * @param recordId          Salesforce record being viewed
     * @param objectApiName     API name of the object
     * @param interactionType   'View' | 'Reveal' | 'Copy'
     * @param timeVisibleSecs   Seconds revealed (Reveal only; 0 for others)
     * @param sessionKey        Client UUID for grouping same-session events
     */
    @AuraEnabled
    public static void logInteraction(
            String  fieldConfigId,
            String  recordId,
            String  objectApiName,
            String  interactionType,
            Integer timeVisibleSecs,
            String  sessionKey) {

        TelemetryService.logInteraction(
            fieldConfigId, recordId, objectApiName,
            interactionType, timeVisibleSecs, sessionKey
        );
    }

    // -------------------------------------------------------------------------
    // Write: batch flush (called on disconnect / navigation-away)
    // -------------------------------------------------------------------------

    /**
     * Accepts a JSON-serialized array of interaction events accumulated by
     * the LWC client during a page session.  Parsing and insert done in bulk.
     *
     * @param eventsJson   JSON string of List<Map<String,Object>> — see
     *                     TelemetryService.logInteractionBatch for shape.
     */
    @AuraEnabled
    public static void flushInteractionBatch(String eventsJson) {
        List<Object> rawList = (List<Object>) JSON.deserializeUntyped(eventsJson);
        List<Map<String, Object>> events = new List<Map<String, Object>>();
        for (Object o : rawList) {
            events.add((Map<String, Object>) o);
        }
        TelemetryService.logInteractionBatch(events);
    }

    // -------------------------------------------------------------------------
    // Read: dashboard data
    // -------------------------------------------------------------------------

    /**
     * Returns aggregated field stats for the Admin Dashboard component.
     *
     * @param objectApiName  e.g. 'Opportunity'
     * @param daysBack       0 = all time; otherwise number of calendar days
     * @return               List of TelemetryService.FieldStats
     */
    @AuraEnabled(cacheable=false)
    public static List<TelemetryService.FieldStats> getFieldStats(
            String objectApiName, Integer daysBack) {
        return TelemetryService.getFieldStats(objectApiName, daysBack);
    }

    // -------------------------------------------------------------------------
    // Read: pilot summary counts (used in dashboard header)
    // -------------------------------------------------------------------------

    public class PilotSummary {
        @AuraEnabled public Integer totalPilotUsers;
        @AuraEnabled public Integer totalInteractions;
        @AuraEnabled public Integer totalReveals;
        @AuraEnabled public Integer fieldsTracked;
        @AuraEnabled public Integer fieldsSafeToHide;
        @AuraEnabled public Date    pilotStartDate;
        @AuraEnabled public Date    pilotEndDate;
    }

    @AuraEnabled(cacheable=false)
    public static PilotSummary getPilotSummary(String objectApiName) {
        PilotSummary summary = new PilotSummary();

        // Pilot dates from the most recently started active pilot
        List<FUT_Pilot_Config__c> pilots = [
            SELECT Start_Date__c, End_Date__c
            FROM FUT_Pilot_Config__c
            WHERE Object_API_Name__c = :objectApiName
            AND   Is_Active__c = true
            ORDER BY Start_Date__c ASC NULLS LAST
            LIMIT 1
        ];
        if (!pilots.isEmpty()) {
            summary.pilotStartDate = pilots[0].Start_Date__c;
            summary.pilotEndDate   = pilots[0].End_Date__c;
        }

        // Fields tracked
        summary.fieldsTracked = [
            SELECT COUNT() FROM FUT_Field_Config__c
            WHERE Object_API_Name__c = :objectApiName
            AND   Is_Tracking_Active__c = true
        ];

        // Fields safe to hide
        summary.fieldsSafeToHide = [
            SELECT COUNT() FROM FUT_Field_Config__c
            WHERE Object_API_Name__c = :objectApiName
            AND   Recommendation__c  = 'Safe to Hide'
        ];

        // Total interactions and reveals
        AggregateResult[] agg = [
            SELECT COUNT(Id) total,
                   SUM(CASE WHEN Interaction_Type__c = 'Reveal' THEN 1 ELSE 0 END) reveals
            FROM FUT_Field_Interaction__c
            WHERE Object_API_Name__c = :objectApiName
        ];
        if (!agg.isEmpty()) {
            summary.totalInteractions = (Integer) agg[0].get('total');
            summary.totalReveals      = (Integer) agg[0].get('reveals');
        }

        // Unique pilot users who interacted
        AggregateResult[] userAgg = [
            SELECT COUNT_DISTINCT(Interacting_User__c) uniqueUsers
            FROM FUT_Field_Interaction__c
            WHERE Object_API_Name__c = :objectApiName
        ];
        if (!userAgg.isEmpty()) {
            summary.totalPilotUsers = (Integer) userAgg[0].get('uniqueUsers');
        }

        return summary;
    }
}
