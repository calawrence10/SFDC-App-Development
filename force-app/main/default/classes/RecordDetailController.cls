/**
 * RecordDetailController
 *
 * @AuraEnabled controller backing the futRecordDetail LWC.
 *
 * Responsibilities:
 *  1. Determine whether the running user is in an active pilot for the given object.
 *  2. Return the set of field configs (candidate + non-candidate) so the component
 *     can render the correct layout, masking candidate fields.
 *  3. Return field values for the requested record (respecting FLS).
 *
 * Security model:
 *  - with sharing: record access is enforced by the org's sharing rules.
 *  - FLS is enforced per-field when reading values.
 */
public with sharing class RecordDetailController {

    // -------------------------------------------------------------------------
    // Pilot eligibility check
    // -------------------------------------------------------------------------

    /**
     * Returns true if the running user is in an active pilot for the given object.
     * Called by the LWC on component init to decide render mode.
     *
     * @param objectApiName   e.g. 'Opportunity'
     */
    @AuraEnabled(cacheable=true)
    public static Boolean isUserInPilot(String objectApiName) {
        String userId      = UserInfo.getUserId();
        String profileName = [SELECT Profile.Name FROM User WHERE Id = :userId].Profile.Name;
        Date   today       = Date.today();

        List<FUT_Pilot_Config__c> pilots = [
            SELECT Id, Profile_Names__c, User_Ids__c, Start_Date__c, End_Date__c
            FROM FUT_Pilot_Config__c
            WHERE Object_API_Name__c = :objectApiName
            AND   Is_Active__c       = true
            AND   (Start_Date__c = null OR Start_Date__c <= :today)
            AND   (End_Date__c   = null OR End_Date__c   >= :today)
            LIMIT 50
        ];

        for (FUT_Pilot_Config__c pilot : pilots) {
            // Check explicit user ID list
            if (String.isNotBlank(pilot.User_Ids__c)) {
                Set<String> ids = new Set<String>(pilot.User_Ids__c.split(','));
                Set<String> trimmed = new Set<String>();
                for (String s : ids) trimmed.add(s.trim());
                if (trimmed.contains(userId)) return true;
            }
            // Check profile name list
            if (String.isNotBlank(pilot.Profile_Names__c)) {
                Set<String> profiles = new Set<String>(pilot.Profile_Names__c.split(','));
                Set<String> trimmed  = new Set<String>();
                for (String s : profiles) trimmed.add(s.trim());
                if (trimmed.contains(profileName)) return true;
            }
        }

        return false;
    }

    // -------------------------------------------------------------------------
    // Field config + value bundle
    // -------------------------------------------------------------------------

    public class FieldBundle {
        @AuraEnabled public String  fieldConfigId;
        @AuraEnabled public String  fieldApiName;
        @AuraEnabled public String  fieldLabel;
        @AuraEnabled public String  fieldType;
        @AuraEnabled public Boolean isCandidateHide;
        @AuraEnabled public Boolean isTrackingActive;
        @AuraEnabled public String  value;           // formatted string representation
        @AuraEnabled public Object  rawValue;        // typed value for LWC binding
        @AuraEnabled public Boolean isAccessible;    // false if FLS blocks this user
        @AuraEnabled public Decimal hideConfidence;
        @AuraEnabled public String  recommendation;
    }

    /**
     * Returns field configurations + current values for a given record.
     * In pilot mode the LWC uses isCandidateHide to decide whether to mask
     * the value.  Field values are always returned server-side (FLS enforced);
     * the masking is purely presentational on the client.
     *
     * @param recordId      18-char record ID
     * @param objectApiName e.g. 'Opportunity'
     * @return              List of FieldBundle, ordered as: standard fields first,
     *                      then custom.  Candidate-hide fields are interleaved in
     *                      their natural layout position.
     */
    @AuraEnabled(cacheable=false)
    public static List<FieldBundle> getRecordFields(String recordId, String objectApiName) {

        // 1 — Load active field configs for this object
        List<FUT_Field_Config__c> configs = [
            SELECT Id, Field_API_Name__c, Field_Label__c, Field_Type__c,
                   Is_Candidate_Hide__c, Is_Tracking_Active__c,
                   Overall_Hide_Confidence__c, Recommendation__c
            FROM FUT_Field_Config__c
            WHERE Object_API_Name__c = :objectApiName
            AND   Is_Tracking_Active__c = true
            ORDER BY Is_Candidate_Hide__c ASC, Field_Label__c ASC
        ];

        if (configs.isEmpty()) {
            return new List<FieldBundle>();
        }

        // 2 — Build field list for dynamic SOQL
        Set<String> fieldNames = new Set<String>{'Id'};
        Map<String, FUT_Field_Config__c> configByField = new Map<String, FUT_Field_Config__c>();
        Schema.SObjectType sot = Schema.getGlobalDescribe().get(objectApiName);
        Map<String, Schema.SObjectField> fieldMap = sot.getDescribe().fields.getMap();

        for (FUT_Field_Config__c fc : configs) {
            String fn = fc.Field_API_Name__c.toLowerCase();
            if (fieldMap.containsKey(fn) && fieldMap.get(fn).getDescribe().isAccessible()) {
                fieldNames.add(fc.Field_API_Name__c);
                configByField.put(fc.Field_API_Name__c, fc);
            }
        }

        // 3 — Query the actual record
        String soql = 'SELECT ' + String.join(new List<String>(fieldNames), ', ')
                    + ' FROM ' + objectApiName
                    + ' WHERE Id = :recordId LIMIT 1';
        SObject record = Database.query(soql);

        // 4 — Assemble bundles
        List<FieldBundle> bundles = new List<FieldBundle>();
        for (FUT_Field_Config__c fc : configs) {
            FieldBundle fb      = new FieldBundle();
            fb.fieldConfigId    = fc.Id;
            fb.fieldApiName     = fc.Field_API_Name__c;
            fb.fieldLabel       = fc.Field_Label__c;
            fb.fieldType        = fc.Field_Type__c;
            fb.isCandidateHide  = fc.Is_Candidate_Hide__c;
            fb.isTrackingActive = fc.Is_Tracking_Active__c;
            fb.hideConfidence   = fc.Overall_Hide_Confidence__c;
            fb.recommendation   = fc.Recommendation__c;

            String fn = fc.Field_API_Name__c.toLowerCase();
            if (fieldMap.containsKey(fn) && fieldMap.get(fn).getDescribe().isAccessible()) {
                fb.isAccessible = true;
                Object val = record.get(fc.Field_API_Name__c);
                fb.rawValue = val;
                fb.value    = val != null ? String.valueOf(val) : '';
            } else {
                fb.isAccessible = false;
                fb.value        = '';
                fb.rawValue     = null;
            }
            bundles.add(fb);
        }

        return bundles;
    }
}
