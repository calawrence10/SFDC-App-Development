/**
 * TelemetryServiceTest
 *
 * Unit tests for TelemetryService — verifies interaction logging, aggregate
 * updates, and the read path used by the admin dashboard.
 */
@IsTest
private class TelemetryServiceTest {

    private static FUT_Field_Config__c insertConfig() {
        FUT_Field_Config__c fc = new FUT_Field_Config__c(
            Name                  = 'Opportunity.Amount',
            Object_API_Name__c    = 'Opportunity',
            Field_API_Name__c     = 'Amount',
            Field_Label__c        = 'Amount',
            Field_Type__c         = 'Currency',
            Is_Tracking_Active__c = true,
            Is_Candidate_Hide__c  = true
        );
        insert fc;
        return fc;
    }

    @IsTest
    static void testLogRevealUpdatesAggregates() {
        FUT_Field_Config__c fc = insertConfig();
        Opportunity opp = new Opportunity(
            Name        = 'Test Opp',
            StageName   = 'Prospecting',
            CloseDate   = Date.today().addDays(30),
            Amount      = 10000
        );
        insert opp;

        Test.startTest();
        TelemetryService.logInteraction(
            fc.Id, opp.Id, 'Opportunity', 'Reveal', 45, 'test-session-uuid'
        );
        Test.stopTest();

        FUT_Field_Interaction__c fi = [
            SELECT Id, Interaction_Type__c, Interacting_User__c,
                   Time_Visible_Seconds__c, Session_Key__c
            FROM FUT_Field_Interaction__c LIMIT 1
        ];
        System.assertEquals('Reveal', fi.Interaction_Type__c);
        System.assertEquals(UserInfo.getUserId(), fi.Interacting_User__c);
        System.assertEquals(45, fi.Time_Visible_Seconds__c);
        System.assertEquals('test-session-uuid', fi.Session_Key__c);

        // Aggregates should be updated
        fc = [SELECT Total_Reveals__c, Unique_Revealers__c, Last_Revealed__c
              FROM FUT_Field_Config__c WHERE Id = :fc.Id];
        System.assertEquals(1, fc.Total_Reveals__c);
        System.assertEquals(1, fc.Unique_Revealers__c);
        System.assertNotEquals(null, fc.Last_Revealed__c);
    }

    @IsTest
    static void testLogViewDoesNotUpdateRevealCounters() {
        FUT_Field_Config__c fc = insertConfig();
        Opportunity opp = new Opportunity(
            Name='Test Opp', StageName='Prospecting',
            CloseDate=Date.today().addDays(30));
        insert opp;

        Test.startTest();
        TelemetryService.logInteraction(
            fc.Id, opp.Id, 'Opportunity', 'View', 0, 'sess-1'
        );
        Test.stopTest();

        fc = [SELECT Total_Reveals__c FROM FUT_Field_Config__c WHERE Id = :fc.Id];
        System.assertEquals(null, fc.Total_Reveals__c,
            'View events should not update reveal counters');
    }

    @IsTest
    static void testInvalidInteractionTypeThrows() {
        FUT_Field_Config__c fc = insertConfig();
        Boolean threw = false;
        try {
            TelemetryService.logInteraction(fc.Id, 'fakeId', 'Opportunity', 'Hover', 0, 'x');
        } catch (Exception e) {
            threw = true;
        }
        System.assert(threw, 'Should throw for unknown interaction type');
    }

    @IsTest
    static void testBatchFlush() {
        FUT_Field_Config__c fc = insertConfig();
        Opportunity opp = new Opportunity(
            Name='Test', StageName='Prospecting',
            CloseDate=Date.today().addDays(10));
        insert opp;

        List<Map<String, Object>> events = new List<Map<String, Object>>{
            new Map<String, Object>{
                'fieldConfigId'   => fc.Id,
                'recordId'        => opp.Id,
                'objectApiName'   => 'Opportunity',
                'interactionType' => 'View',
                'timeVisibleSecs' => 0,
                'sessionKey'      => 'batch-sess'
            },
            new Map<String, Object>{
                'fieldConfigId'   => fc.Id,
                'recordId'        => opp.Id,
                'objectApiName'   => 'Opportunity',
                'interactionType' => 'Reveal',
                'timeVisibleSecs' => 30,
                'sessionKey'      => 'batch-sess'
            }
        };

        Test.startTest();
        TelemetryService.logInteractionBatch(events);
        Test.stopTest();

        Integer count = [SELECT COUNT() FROM FUT_Field_Interaction__c];
        System.assertEquals(2, count, 'Both events should be inserted');
    }

    @IsTest
    static void testGetFieldStats() {
        FUT_Field_Config__c fc = insertConfig();
        fc.Is_Tracking_Active__c = true;
        fc.Overall_Hide_Confidence__c = 75.0;
        fc.Recommendation__c = 'Safe to Hide';
        fc.Population_Score__c = 20;
        update fc;

        Test.startTest();
        List<TelemetryService.FieldStats> stats =
            TelemetryService.getFieldStats('Opportunity', 0);
        Test.stopTest();

        System.assertEquals(1, stats.size());
        System.assertEquals('Amount', stats[0].fieldApiName);
        System.assertEquals(75.0, stats[0].hideConfidence);
    }
}
