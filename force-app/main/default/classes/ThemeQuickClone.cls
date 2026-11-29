/**
 * ThemeQuickClone — fast in-org clone of a StoreConnect theme (dev tooling).
 *
 * Replaces the row-at-a-time REST clone (scripts/sc-clone-theme.py, ~8-9 min)
 * with an in-org Apex clone that finishes in seconds. Used to spin up a
 * per-ticket preview theme from the daily `main` snapshot.
 *
 * Flow:
 *   1. cloneTheme() inserts the new s_c__Theme__c synchronously and returns its
 *      Id right away, so the caller can open ?theme-preview=<id> immediately.
 *      The new theme's Name carries a " (building)" suffix while its children
 *      copy. The suffix is removed when the copy finishes — that "done" signal
 *      needs no new fields. A failed copy leaves a " (FAILED)" marker instead.
 *   2. A chained Queueable copies the theme's children in heap-bounded chunks:
 *      variables, assets, locales, each locale's translations, then templates.
 *      Templates hold the large Content (up to 131 KB), so they copy in small
 *      chunks; everything else is tiny and copies in large chunks. Each chunk
 *      runs in its own async transaction (fresh 12 MB heap), so the job scales
 *      as the theme grows.
 *
 * Copy rule (per child record): copy every createable field EXCEPT unique,
 * external-id, and lookup fields. That drops s_c__sC_Id__c and the
 * s_c__Unique_Theme_*__c keys — the managed package regenerates those from the
 * NEW theme on insert (verified: a cloned template's Unique_Theme_Key comes out
 * as "<newThemeId>:<key>" with a fresh sC_Id) — and drops lookups, since the
 * parent FK is set explicitly to the new parent. This reproduces the field set
 * the proven Python clone copies and adapts automatically to new writable
 * fields. The serve path keys off (theme id + key), never the unique key.
 *
 * Runs "without sharing" so a dev/admin clone copies every child regardless of
 * record sharing. Deploy with RunSpecifiedTests + ThemeQuickCloneTest.
 */
public without sharing class ThemeQuickClone implements Queueable {

    // Heap lives entirely in templates (Content up to 131 KB) — copy those in
    // small chunks. Every other child is tiny, so copy those in large chunks.
    private static final Integer TEMPLATE_CHUNK  = 25;
    private static final Integer SMALL_CHUNK     = 200;
    private static final String  BUILDING_SUFFIX = ' (building)';
    private static final Integer MAX_NAME_LEN    = 80;   // s_c__Theme__c.Name is a standard 80-char Name field

    // Ordered copy phases; one bounded unit of work runs per execute().
    private enum Phase { VARIABLES, ASSETS, LOCALES, TRANSLATIONS, TEMPLATES, FINALIZE }

    // ----- Queueable state (serialized and carried across the chain) -----
    private final Id sourceThemeId;
    private final Id newThemeId;
    private final String finalName;
    private Phase currentPhase;         // named to avoid the case-insensitive clash with the Phase type
    private Id cursor;                  // keyset cursor within a chunked phase
    private Map<Id, Id> localeIdMap;    // source locale Id -> new locale Id
    private List<Id> localesToDo;       // source locale ids awaiting translation copy
    @TestVisible private Boolean done = false;

    public class CloneException extends Exception {}

    // =====================================================================
    // Entry points
    // =====================================================================

    /**
     * Clone `sourceThemeId` into a new theme named `newName`. Inserts the parent
     * synchronously and returns the new theme Id; children copy asynchronously.
     * The new theme shows "<newName> (building)" until the copy completes.
     */
    public static Id cloneTheme(Id sourceThemeId, String newName) {
        if (sourceThemeId == null) throw new CloneException('sourceThemeId is required');
        if (String.isBlank(newName)) throw new CloneException('newName is required');
        Integer maxBase = MAX_NAME_LEN - BUILDING_SUFFIX.length();
        if (newName.length() > maxBase) {
            throw new CloneException('newName too long (max ' + maxBase + ' chars so the "(building)" marker fits)');
        }
        // Confirms the source exists (throws QueryException with a clear cause if not).
        s_c__Theme__c seed = [SELECT Id FROM s_c__Theme__c WHERE Id = :sourceThemeId LIMIT 1];

        // Record-cloned themes render with Imported=false (matches every working
        // preview clone and the live active theme); Imported=true only marks
        // themes created by the importer.
        s_c__Theme__c clone = new s_c__Theme__c(
            Name = newName + BUILDING_SUFFIX,
            s_c__Imported__c = false
        );
        insert clone;

        System.enqueueJob(new ThemeQuickClone(seed.Id, clone.Id, newName));
        return clone.Id;
    }

    /**
     * Quick-clone overload: names the copy "<source name> copy" (capped to fit
     * the Name field). Handy for a one-click clone from anonymous Apex or the
     * Themes list-view button.
     */
    public static Id cloneTheme(Id sourceThemeId) {
        if (sourceThemeId == null) throw new CloneException('sourceThemeId is required');
        s_c__Theme__c seed = [SELECT Name FROM s_c__Theme__c WHERE Id = :sourceThemeId LIMIT 1];
        return cloneTheme(sourceThemeId, deriveCopyName(seed.Name));
    }

    private static String deriveCopyName(String base) {
        String candidate = (String.isBlank(base) ? 'Theme' : base) + ' copy';
        Integer maxBase = MAX_NAME_LEN - BUILDING_SUFFIX.length();
        return candidate.length() > maxBase ? candidate.left(maxBase) : candidate;
    }

    public class CloneRequest {
        @InvocableVariable(required=true label='Source Theme Id') public Id sourceThemeId;
        @InvocableVariable(required=true label='New Theme Name')  public String newName;
    }

    @InvocableMethod(label='Quick Clone Theme'
                     description='Clones a StoreConnect theme; children copy asynchronously. Returns the new theme Id.')
    public static List<Id> cloneThemeInvocable(List<CloneRequest> requests) {
        List<Id> out = new List<Id>();
        for (CloneRequest r : requests) out.add(cloneTheme(r.sourceThemeId, r.newName));
        return out;
    }

    @TestVisible
    private ThemeQuickClone(Id sourceThemeId, Id newThemeId, String finalName) {
        this.sourceThemeId = sourceThemeId;
        this.newThemeId = newThemeId;
        this.finalName = finalName;
        this.currentPhase = Phase.VARIABLES;
        this.cursor = null;
        this.localeIdMap = new Map<Id, Id>();
    }

    // =====================================================================
    // Queueable — one bounded unit of work per execute(), then re-enqueue
    // =====================================================================

    public void execute(QueueableContext ctx) {
        try {
            switch on currentPhase {
                when VARIABLES    { copyPhase('s_c__Theme_Variable__c', 's_c__Theme_Id__c', sourceThemeId, newThemeId, SMALL_CHUNK,    Phase.ASSETS); }
                when ASSETS       { copyPhase('s_c__Theme_Asset__c',    's_c__Theme_Id__c', sourceThemeId, newThemeId, SMALL_CHUNK,    Phase.LOCALES); }
                when LOCALES      { copyLocales(); }
                when TRANSLATIONS { copyTranslations(); }
                when TEMPLATES    { copyPhase('s_c__Theme_Template__c', 's_c__Theme_Id__c', sourceThemeId, newThemeId, TEMPLATE_CHUNK, Phase.FINALIZE); }
                when FINALIZE     { finalizeClone(); }
            }
        } catch (Exception e) {
            markFailed(e);   // commit a visible marker; do NOT rethrow (rethrow rolls the marker back)
        }
    }

    // ----- generic chunked phase (variables, assets, templates) -----
    private void copyPhase(String obj, String fkField, Id parentId, Id newParentId, Integer chunk, Phase next) {
        Id newCursor = copyChunk(obj, fkField, parentId, newParentId, chunk);
        if (newCursor != null) {
            cursor = newCursor;          // same phase, keep paging
        } else {
            currentPhase = next;
            cursor = null;
        }
        enqueueNext();
    }

    // ----- locales: copy all, remember old->new ids for the translation phase -----
    private void copyLocales() {
        Id themeId = sourceThemeId;
        List<String> fields = copyableFields('s_c__Theme_Locale__c');
        List<SObject> src = Database.query(
            'SELECT Id, ' + String.join(fields, ', ') +
            ' FROM s_c__Theme_Locale__c WHERE s_c__Theme_Id__c = :themeId ORDER BY Id ASC'
        );
        if (!src.isEmpty()) {
            SObjectType t = Schema.getGlobalDescribe().get('s_c__Theme_Locale__c');
            List<SObject> clones = new List<SObject>();
            for (SObject row : src) {
                SObject c = t.newSObject();
                for (String f : fields) c.put(f, row.get(f));
                c.put('s_c__Theme_Id__c', newThemeId);
                // The platform keeps one default locale across the whole org, not per
                // theme: a clone inserted as default takes the flag off the source
                // theme's locale, which then blocks the live theme's deploys.
                c.put('s_c__Default__c', false);
                clones.add(c);
            }
            insert clones;
            for (Integer i = 0; i < src.size(); i++) {
                localeIdMap.put((Id) src[i].get('Id'), (Id) clones[i].get('Id'));
            }
        }
        localesToDo = new List<Id>(localeIdMap.keySet());
        currentPhase = Phase.TRANSLATIONS;
        cursor = null;
        enqueueNext();
    }

    // ----- translations: page through each locale's rows, repointed to the new locale -----
    private void copyTranslations() {
        if (localesToDo == null || localesToDo.isEmpty()) {
            currentPhase = Phase.TEMPLATES;
            cursor = null;
            enqueueNext();
            return;
        }
        Id srcLocale = localesToDo[0];
        Id newLocale = localeIdMap.get(srcLocale);
        Id newCursor = copyChunk('s_c__Locale_Translation__c', 's_c__Theme_Locale_Id__c', srcLocale, newLocale, SMALL_CHUNK);
        if (newCursor != null) {
            cursor = newCursor;          // more rows for this locale
        } else {
            localesToDo.remove(0);       // this locale is done
            cursor = null;
            if (localesToDo.isEmpty()) currentPhase = Phase.TEMPLATES;
        }
        enqueueNext();
    }

    // ----- copy one keyset chunk; returns the new cursor, or null when exhausted -----
    private Id copyChunk(String obj, String fkField, Id parentId, Id newParentId, Integer chunk) {
        List<String> fields = copyableFields(obj);
        Id cursorId = cursor;
        Integer lim = chunk;
        String soql = 'SELECT Id, ' + String.join(fields, ', ') +
            ' FROM ' + obj +
            ' WHERE ' + fkField + ' = :parentId' +
            (cursorId == null ? '' : ' AND Id > :cursorId') +
            ' ORDER BY Id ASC LIMIT :lim';
        List<SObject> src = Database.query(soql);
        if (src.isEmpty()) return null;

        SObjectType t = Schema.getGlobalDescribe().get(obj);
        List<SObject> clones = new List<SObject>();
        for (SObject row : src) {
            SObject c = t.newSObject();
            for (String f : fields) c.put(f, row.get(f));   // Content copied by reference — no heap doubling
            c.put(fkField, newParentId);
            clones.add(c);
        }
        insert clones;
        return src.size() == chunk ? (Id) src[src.size() - 1].get('Id') : null;
    }

    private void finalizeClone() {
        update new s_c__Theme__c(Id = newThemeId, Name = finalName);   // strip the "(building)" marker
        done = true;
    }

    private void markFailed(Exception e) {
        String failedName = finalName + ' (FAILED)';
        if (failedName.length() > MAX_NAME_LEN) failedName = failedName.left(MAX_NAME_LEN);
        try {
            update new s_c__Theme__c(Id = newThemeId, Name = failedName);
        } catch (Exception ignored) { /* theme may be gone; nothing more we can do */ }
        System.debug(LoggingLevel.ERROR, 'ThemeQuickClone failed at phase ' + currentPhase + ': ' + e);
        done = true;
    }

    private void enqueueNext() {
        if (Test.isRunningTest()) return;   // chaining is capped in tests; the test drives execute() directly
        System.enqueueJob(this);
    }

    // Createable fields worth copying: skip unique / external-id (sC_Id + the
    // Unique_Theme_* keys, all regenerated by the managed package) and skip
    // lookups (the parent FK is set explicitly). Cached per object.
    private static final Map<String, List<String>> FIELD_CACHE = new Map<String, List<String>>();
    private static List<String> copyableFields(String obj) {
        if (FIELD_CACHE.containsKey(obj)) return FIELD_CACHE.get(obj);
        List<String> out = new List<String>();
        for (Schema.SObjectField sf : Schema.getGlobalDescribe().get(obj).getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult d = sf.getDescribe();
            if (!d.isCreateable() || d.isUnique() || d.isExternalId()) continue;
            if (d.getType() == Schema.DisplayType.REFERENCE) continue;
            out.add(d.getName());
        }
        FIELD_CACHE.put(obj, out);
        return out;
    }
}
