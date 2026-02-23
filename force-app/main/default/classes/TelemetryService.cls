/**
 * TelemetryService
 *
 * Core service for recording and querying field-level interaction telemetry.
 *
 * Architecture decisions:
 *  - Uses Platform Events (FUT_Field_Interaction__e) as a buffer when called
 *    from LWC to avoid DML-in-visualforce concerns and to decouple the page
 *    load from the write.  A trigger on the platform event fans out into
 *    FUT_Field_Interaction__c records.
 *  - Falls back to direct DML when called from Apex (e.g., batch, tests).
 *  - Aggregation queries are used to power the Admin Dashboard without
 *    requiring a separate roll-up / batch step for most metrics.
 */
public with sharing class TelemetryService {

    // -------------------------------------------------------------------------
    // Write path
    // -------------------------------------------------------------------------

    /**
     * Record a single field interaction event.
     * Should be called from @AuraEnabled controller methods; the controller
     * publishes a Platform Event so this method stays lightweight.
     *
     * @param fieldConfigId     Id of FUT_Field_Config__c
     * @param recordId          18-char SF record ID being viewed
     * @param objectApiName     API name of the object
     * @param interactionType   'View' | 'Reveal' | 'Copy'
     * @param timeVisibleSecs   Seconds revealed (for Reveal type; 0 otherwise)
     * @param sessionKey        UUID from the LWC client session
     */
    public static void logInteraction(
            String  fieldConfigId,
            String  recordId,
            String  objectApiName,
            String  interactionType,
            Integer timeVisibleSecs,
            String  sessionKey) {

        // Validate interaction type
        Set<String> validTypes = new Set<String>{'View', 'Reveal', 'Copy'};
        if (!validTypes.contains(interactionType)) {
            throw new IllegalArgumentException('Invalid interaction type: ' + interactionType);
        }

        FUT_Field_Interaction__c interaction = new FUT_Field_Interaction__c(
            Field_Config__c       = fieldConfigId,
            Record_Id__c          = recordId,
            Object_API_Name__c    = objectApiName,
            Interaction_Type__c   = interactionType,
            Interacting_User__c   = UserInfo.getUserId(),
            Interaction_Time__c   = System.now(),
            Time_Visible_Seconds__c = timeVisibleSecs,
            Session_Key__c        = sessionKey
        );

        insert interaction;

        // Keep aggregate counters on FUT_Field_Config__c current
        if (interactionType == 'Reveal') {
            updateRevealAggregates(fieldConfigId);
        }
    }

    /**
     * Batch-record interactions (used when LWC flushes a buffer of views
     * collected during a page session on disconnect/navigation).
     */
    public static void logInteractionBatch(List<Map<String, Object>> events) {
        List<FUT_Field_Interaction__c> interactions = new List<FUT_Field_Interaction__c>();
        Set<String> revealedConfigIds = new Set<String>();

        for (Map<String, Object> e : events) {
            String iType = (String) e.get('interactionType');
            Set<String> validTypes = new Set<String>{'View', 'Reveal', 'Copy'};
            if (!validTypes.contains(iType)) continue;

            FUT_Field_Interaction__c fi = new FUT_Field_Interaction__c(
                Field_Config__c         = (String) e.get('fieldConfigId'),
                Record_Id__c            = (String) e.get('recordId'),
                Object_API_Name__c      = (String) e.get('objectApiName'),
                Interaction_Type__c     = iType,
                Interacting_User__c     = UserInfo.getUserId(),
                Interaction_Time__c     = System.now(),
                Time_Visible_Seconds__c = (Integer) e.get('timeVisibleSecs'),
                Session_Key__c          = (String) e.get('sessionKey')
            );
            interactions.add(fi);
            if (iType == 'Reveal') {
                revealedConfigIds.add((String) e.get('fieldConfigId'));
            }
        }

        if (!interactions.isEmpty()) {
            insert interactions;
        }

        for (String cfgId : revealedConfigIds) {
            updateRevealAggregates(cfgId);
        }
    }

    // -------------------------------------------------------------------------
    // Aggregate helpers
    // -------------------------------------------------------------------------

    private static void updateRevealAggregates(String fieldConfigId) {
        AggregateResult[] agg = [
            SELECT COUNT(Id) totalReveals,
                   COUNT_DISTINCT(Interacting_User__c) uniqueRevealers,
                   MAX(Interaction_Time__c) lastRevealed
            FROM FUT_Field_Interaction__c
            WHERE Field_Config__c = :fieldConfigId
            AND   Interaction_Type__c = 'Reveal'
        ];

        if (agg.isEmpty()) return;

        FUT_Field_Config__c fc = new FUT_Field_Config__c(
            Id               = fieldConfigId,
            Total_Reveals__c = (Integer) agg[0].get('totalReveals'),
            Unique_Revealers__c = (Integer) agg[0].get('uniqueRevealers'),
            Last_Revealed__c = (DateTime) agg[0].get('lastRevealed')
        );
        update fc;
    }

    // -------------------------------------------------------------------------
    // Read path (used by Admin Dashboard)
    // -------------------------------------------------------------------------

    public class FieldStats {
        @AuraEnabled public String  fieldConfigId;
        @AuraEnabled public String  fieldApiName;
        @AuraEnabled public String  fieldLabel;
        @AuraEnabled public Integer totalViews;
        @AuraEnabled public Integer totalReveals;
        @AuraEnabled public Integer uniqueRevealers;
        @AuraEnabled public DateTime lastRevealed;
        @AuraEnabled public Decimal  populationScore;
        @AuraEnabled public Decimal  hideConfidence;
        @AuraEnabled public String   recommendation;
    }

    /**
     * Returns per-field interaction statistics for an object, joined with
     * scoring metadata.  Suitable for the Admin Dashboard component.
     *
     * @param objectApiName   API name of the SObject (e.g. 'Opportunity')
     * @param daysBack        How many calendar days of data to include (0 = all time)
     * @return                List of FieldStats, ordered by totalReveals desc
     */
    public static List<FieldStats> getFieldStats(String objectApiName, Integer daysBack) {
        Map<String, FUT_Field_Config__c> configMap = new Map<String, FUT_Field_Config__c>();
        for (FUT_Field_Config__c fc : [
                SELECT Id, Field_API_Name__c, Field_Label__c,
                       Total_Reveals__c, Unique_Revealers__c, Last_Revealed__c,
                       Population_Score__c, Overall_Hide_Confidence__c, Recommendation__c
                FROM FUT_Field_Config__c
                WHERE Object_API_Name__c = :objectApiName
                AND   Is_Tracking_Active__c = true
                ORDER BY Overall_Hide_Confidence__c DESC NULLS LAST
                LIMIT 200]) {
            configMap.put(fc.Id, fc);
        }

        // Aggregate view counts over the requested period
        DateTime since = daysBack > 0 ? System.now().addDays(-daysBack) : null;
        String viewQuery = 'SELECT Field_Config__c, COUNT(Id) views '
                         + 'FROM FUT_Field_Interaction__c '
                         + 'WHERE Interaction_Type__c = \'View\' '
                         + 'AND Field_Config__c IN :configIds '
                         + (since != null ? 'AND Interaction_Time__c >= :since ' : '')
                         + 'GROUP BY Field_Config__c';

        Set<String> configIds = configMap.keySet();
        Map<String, Integer> viewCounts = new Map<String, Integer>();
        for (AggregateResult ar : Database.query(viewQuery)) {
            viewCounts.put((String) ar.get('Field_Config__c'), (Integer) ar.get('views'));
        }

        List<FieldStats> results = new List<FieldStats>();
        for (String configId : configMap.keySet()) {
            FUT_Field_Config__c fc = configMap.get(configId);
            FieldStats fs       = new FieldStats();
            fs.fieldConfigId    = fc.Id;
            fs.fieldApiName     = fc.Field_API_Name__c;
            fs.fieldLabel       = fc.Field_Label__c;
            fs.totalViews       = viewCounts.containsKey(configId) ? viewCounts.get(configId) : 0;
            fs.totalReveals     = fc.Total_Reveals__c != null ? (Integer) fc.Total_Reveals__c : 0;
            fs.uniqueRevealers  = fc.Unique_Revealers__c != null ? (Integer) fc.Unique_Revealers__c : 0;
            fs.lastRevealed     = fc.Last_Revealed__c;
            fs.populationScore  = fc.Population_Score__c;
            fs.hideConfidence   = fc.Overall_Hide_Confidence__c;
            fs.recommendation   = fc.Recommendation__c;
            results.add(fs);
        }

        // Sort by reveals desc, then hide confidence desc
        results.sort(new FieldStatsComparator());
        return results;
    }

    private class FieldStatsComparator implements Comparator<FieldStats> {
        public Integer compare(FieldStats a, FieldStats b) {
            // More reveals = more usage = sort first when evaluating what to keep
            if (b.totalReveals != a.totalReveals) return b.totalReveals - a.totalReveals;
            // Tie-break on hide confidence (lower = less safe to hide = more important)
            Decimal aConf = a.hideConfidence != null ? a.hideConfidence : 0;
            Decimal bConf = b.hideConfidence != null ? b.hideConfidence : 0;
            return (Integer) (aConf - bConf);
        }
    }
}
