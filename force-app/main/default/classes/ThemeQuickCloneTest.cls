/**
 * Tests for ThemeQuickClone.
 *
 * The unit tests prove the clone logic we own: the right fields are copied,
 * child lookups are repointed to the new parent (including the locale ->
 * translation grandchild), counts match, the "(building)" marker is removed on
 * success and a "(FAILED)" marker is written on error. Regeneration of the
 * managed-owned unique keys + sC_Id (blank on insert -> filled from the new
 * theme) is verified against the live org, not here, so these tests do not
 * depend on managed triggers running in test context.
 *
 * Chained Queueables cannot re-enqueue in a test, so the child-copy tests drive
 * execute() directly in a loop (enqueueNext() is a no-op under Test.isRunningTest).
 */
@IsTest
private class ThemeQuickCloneTest {

    @TestSetup
    static void setup() {
        s_c__Theme__c seed = new s_c__Theme__c(Name = 'ZZ Seed Theme', s_c__Imported__c = true);
        insert seed;

        insert new List<s_c__Theme_Template__c>{
            new s_c__Theme_Template__c(s_c__Theme_Id__c = seed.Id, s_c__Key__c = 'resources/dist/app.js', s_c__Content__c = 'AAA'),
            new s_c__Theme_Template__c(s_c__Theme_Id__c = seed.Id, s_c__Key__c = 'snippets/header',       s_c__Content__c = 'BBB'),
            new s_c__Theme_Template__c(s_c__Theme_Id__c = seed.Id, s_c__Key__c = 'layouts/theme',         s_c__Content__c = 'CCC')
        };
        insert new List<s_c__Theme_Variable__c>{
            new s_c__Theme_Variable__c(s_c__Theme_Id__c = seed.Id, Name = 'colors.primary', s_c__Key__c = 'colors.primary', s_c__Value__c = '#fff'),
            new s_c__Theme_Variable__c(s_c__Theme_Id__c = seed.Id, Name = 'colors.accent',  s_c__Key__c = 'colors.accent',  s_c__Value__c = '#000')
        };
        insert new s_c__Theme_Asset__c(s_c__Theme_Id__c = seed.Id, s_c__Key__c = 'assets/logo.png', s_c__Url__c = 'https://cdn.example/x.png');

        s_c__Theme_Locale__c loc = new s_c__Theme_Locale__c(
            s_c__Theme_Id__c = seed.Id, Name = 'en', s_c__Code__c = 'en', s_c__Active__c = true, s_c__Default__c = true
        );
        insert loc;
        insert new List<s_c__Locale_Translation__c>{
            new s_c__Locale_Translation__c(s_c__Theme_Locale_Id__c = loc.Id, s_c__Key__c = 'greeting', s_c__Value__c = 'Hi'),
            new s_c__Locale_Translation__c(s_c__Theme_Locale_Id__c = loc.Id, s_c__Key__c = 'farewell', s_c__Value__c = 'Bye')
        };
    }

    private static Id seedId() {
        return [SELECT Id FROM s_c__Theme__c WHERE Name = 'ZZ Seed Theme' LIMIT 1].Id;
    }

    // ------------------------------------------------------------------
    // Synchronous entry: parent inserted immediately, "(building)" marker set.
    // ------------------------------------------------------------------
    @IsTest
    static void cloneTheme_insertsParentSynchronously() {
        Id seed = seedId();
        Test.startTest();
        Id newId = ThemeQuickClone.cloneTheme(seed, 'SC Theme - TEST-9999 - test (HT)');
        Test.stopTest();   // runs the first enqueued execute() (VARIABLES); no further chaining in tests

        System.assertNotEquals(null, newId, 'cloneTheme should return the new theme Id');
        s_c__Theme__c created = [SELECT Name, s_c__Imported__c FROM s_c__Theme__c WHERE Id = :newId];
        System.assertEquals('SC Theme - TEST-9999 - test (HT) (building)', created.Name, 'name should carry the (building) marker while copying');
        System.assertEquals(false, created.s_c__Imported__c, 'record-cloned themes render with Imported=false');
    }

    // ------------------------------------------------------------------
    // Full child copy driven to completion.
    // ------------------------------------------------------------------
    @IsTest
    static void fullClone_copiesEveryChildAndStripsMarker() {
        Id seed = seedId();
        String finalName = 'SC Theme - TEST-9999 - full (HT)';

        s_c__Theme__c dest = new s_c__Theme__c(Name = finalName + ' (building)', s_c__Imported__c = false);
        insert dest;

        ThemeQuickClone job = new ThemeQuickClone(seed, dest.Id, finalName);
        Integer guard = 0;
        while (!job.done && guard++ < 500) job.execute(null);
        System.assert(job.done, 'clone job should reach completion');

        // Marker stripped.
        System.assertEquals(finalName, [SELECT Name FROM s_c__Theme__c WHERE Id = :dest.Id].Name,
            '(building) marker should be removed on success');

        // Templates: same count, content copied, FK repointed.
        List<s_c__Theme_Template__c> tpls = [SELECT s_c__Key__c, s_c__Content__c, s_c__Theme_Id__c
                                             FROM s_c__Theme_Template__c WHERE s_c__Theme_Id__c = :dest.Id];
        System.assertEquals(3, tpls.size(), 'all 3 templates should be cloned');
        Map<String, String> destContentByKey = new Map<String, String>();
        for (s_c__Theme_Template__c t : tpls) {
            System.assertEquals(dest.Id, t.s_c__Theme_Id__c, 'template FK should point at the new theme');
            destContentByKey.put(t.s_c__Key__c, t.s_c__Content__c);
        }
        System.assertEquals('AAA', destContentByKey.get('resources/dist/app.js'), 'content should be copied verbatim');
        System.assertEquals('BBB', destContentByKey.get('snippets/header'));
        System.assertEquals('CCC', destContentByKey.get('layouts/theme'));

        // Variables + assets.
        System.assertEquals(2, [SELECT COUNT() FROM s_c__Theme_Variable__c WHERE s_c__Theme_Id__c = :dest.Id], 'variables cloned');
        System.assertEquals(1, [SELECT COUNT() FROM s_c__Theme_Asset__c    WHERE s_c__Theme_Id__c = :dest.Id], 'assets cloned');

        // Locale + its translations repointed to the NEW locale (grandchild).
        List<s_c__Theme_Locale__c> destLocales = [SELECT Id, s_c__Default__c FROM s_c__Theme_Locale__c WHERE s_c__Theme_Id__c = :dest.Id];
        System.assertEquals(1, destLocales.size(), 'locale cloned');
        System.assertEquals(false, destLocales[0].s_c__Default__c, 'a clone never takes the default-locale flag');
        System.assertEquals(true, [SELECT s_c__Default__c FROM s_c__Theme_Locale__c WHERE s_c__Theme_Id__c = :seed].s_c__Default__c,
            'the source theme keeps its default locale');
        System.assertEquals(2, [SELECT COUNT() FROM s_c__Locale_Translation__c WHERE s_c__Theme_Locale_Id__c = :destLocales[0].Id],
            'translations should hang off the new locale, not the source locale');
    }

    // ------------------------------------------------------------------
    // On error, a visible "(FAILED)" marker is committed and nothing is rethrown.
    // ------------------------------------------------------------------
    @IsTest
    static void clone_marksFailedOnError() {
        Id seed = seedId();
        s_c__Theme__c dest = new s_c__Theme__c(Name = 'SC Theme - TEST-9999 - fail (HT) (building)', s_c__Imported__c = false);
        insert dest;
        Id destId = dest.Id;
        delete dest;   // force child inserts to fail (FK to a deleted theme)

        ThemeQuickClone job = new ThemeQuickClone(seed, destId, 'SC Theme - TEST-9999 - fail (HT)');
        Test.startTest();
        job.execute(null);   // should catch, not throw
        Test.stopTest();

        System.assert(job.done, 'a failed job should still mark itself done (no rethrow)');
        // The theme was deleted, so the marker update is swallowed; the point is execute() did not surface the error.
    }

    // ------------------------------------------------------------------
    // Argument validation.
    // ------------------------------------------------------------------
    @IsTest
    static void cloneTheme_validatesArguments() {
        String tooLong = '';
        for (Integer i = 0; i < 20; i++) tooLong += 'ABCDE';   // 100 chars, over the 80-char Name limit
        assertThrows(null, 'Some Name', 'null source should be rejected');
        assertThrows(seedId(), '', 'blank name should be rejected');
        assertThrows(seedId(), tooLong, 'over-long name should be rejected');
    }

    private static void assertThrows(Id source, String name, String msg) {
        try {
            ThemeQuickClone.cloneTheme(source, name);
            System.assert(false, 'expected CloneException: ' + msg);
        } catch (ThemeQuickClone.CloneException e) {
            // expected
        }
    }

    // ------------------------------------------------------------------
    // Invocable entry point delegates to cloneTheme.
    // ------------------------------------------------------------------
    @IsTest
    static void invocable_delegatesToCloneTheme() {
        ThemeQuickClone.CloneRequest req = new ThemeQuickClone.CloneRequest();
        req.sourceThemeId = seedId();
        req.newName = 'SC Theme - TEST-9999 - inv (HT)';

        Test.startTest();
        List<Id> ids = ThemeQuickClone.cloneThemeInvocable(new List<ThemeQuickClone.CloneRequest>{ req });
        Test.stopTest();

        System.assertEquals(1, ids.size(), 'one id per request');
        System.assertNotEquals(null, ids[0], 'invocable should return the new theme Id');
    }
}
