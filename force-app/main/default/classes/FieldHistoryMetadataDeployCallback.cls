/**
 * Deployment callback used when Field_History_Config__mdt records are created or
 * updated from the admin LWC via the Metadata API. Salesforce invokes this class
 * asynchronously once the metadata deployment finishes; we simply log the
 * outcome so administrators can trace deployments in the debug logs.
 */
public class FieldHistoryMetadataDeployCallback implements Metadata.DeployCallback {
    public void handleResult(Metadata.DeployResult result, Metadata.DeployCallbackContext context) {
        if (result == null) {
            return;
        }
        if (result.status == Metadata.DeployStatus.Succeeded) {
            System.debug(LoggingLevel.INFO,
                'Field history config deployment succeeded. Job Id: ' + result.id);
        } else {
            System.debug(LoggingLevel.ERROR,
                'Field history config deployment finished with status ' + result.status +
                '. Job Id: ' + result.id + '. Errors: ' + result.details);
        }
    }
}
