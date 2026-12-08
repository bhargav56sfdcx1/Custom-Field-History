/**
 * Starts the Big Object archive batch immediately, without waiting for the
 * nightly schedule.
 *
 * Usage:
 *   // Same retention as the nightly job (the saved value, or 7 days):
 *   Id jobId = FieldHistoryArchiveRunner.run();
 *
 *   // Archive every history row already saved, including rows created today:
 *   Id jobId = FieldHistoryArchiveRunner.run(0);
 */
public with sharing class FieldHistoryArchiveRunner {

    public static Id run() {
        return Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
    }

    /** Pass 0 to include rows created today. Any other non-negative number is the age cutoff in days. */
    public static Id run(Integer retentionDays) {
        return Database.executeBatch(new FieldHistoryArchiveBatch(retentionDays), 200);
    }
}
