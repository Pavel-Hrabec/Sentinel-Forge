# Scenario telemetry and independent detections

A telemetry package selects events. Its detections are separate scheduled rules with separate names, severities and incidents. Selecting another package reuses shared rules by stable ID. Default deployment creates missing rules and preserves existing definitions. The prior single-scenario rules are disabled only after the replacement set is available.

There are **34 independent behavior definitions** and **six focused archive detections**. The archive detections keep their cross-table evidence checks for their individual use cases. Ordinary successful sign-ins in the credential-theft and ransomware packages remain context rather than becoming unsupported detections.

## Rule inventory

| Detection | Severity | KQL |
|---|---|---|
| Multiple MFA requests rejected | Medium | [sf-mfa-rejections](../detections/behaviors/sf-mfa-rejections.kql) |
| Successful sign-in with reported identity risk | Medium | [sf-risky-signin](../detections/behaviors/sf-risky-signin.kql) |
| Application permission consent granted | Medium | [sf-application-consent](../detections/behaviors/sf-application-consent.kql) |
| Mailbox forwarding rule changed | Medium | [sf-mailbox-forwarding](../detections/behaviors/sf-mailbox-forwarding.kql) |
| Privileged role activated | Low | [sf-privileged-role-activation](../detections/behaviors/sf-privileged-role-activation.kql) |
| Local administrator group membership changed | Medium | [sf-local-admin-membership](../detections/behaviors/sf-local-admin-membership.kql) |
| LSASS process access observed | Medium | [sf-lsass-process-access](../detections/behaviors/sf-lsass-process-access.kql) |
| Windows service installed | Medium | [sf-windows-service-installation](../detections/behaviors/sf-windows-service-installation.kql) |
| Windows Security log cleared | High | [sf-security-log-cleared](../detections/behaviors/sf-security-log-cleared.kql) |
| DevOps personal access token used | Low | [sf-devops-pat-use](../detections/behaviors/sf-devops-pat-use.kql) |
| Application credential changed | Medium | [sf-application-credential-change](../detections/behaviors/sf-application-credential-change.kql) |
| Container application configuration write | Low | [sf-container-app-write](../detections/behaviors/sf-container-app-write.kql) |
| Burst of Key Vault secret reads | Medium | [sf-key-vault-read-burst](../detections/behaviors/sf-key-vault-read-burst.kql) |
| Command execution requested in Kubernetes pod | Medium | [sf-kubernetes-pod-exec](../detections/behaviors/sf-kubernetes-pod-exec.kql) |
| Repeated authentication failures with successful account access | Medium | [sf-password-attack](../detections/behaviors/sf-password-attack.kql) |
| RDP network access with remote authentication | Medium | [sf-rdp-access](../detections/behaviors/sf-rdp-access.kql) |
| Remote service authentication | Medium | [sf-remote-service-authentication](../detections/behaviors/sf-remote-service-authentication.kql) |
| System and account discovery commands executed | Low | [sf-discovery-commands](../detections/behaviors/sf-discovery-commands.kql) |
| Credential dumping process indicators | High | [sf-credential-dumping-process](../detections/behaviors/sf-credential-dumping-process.kql) |
| Sensitive credential file access | High | [sf-credential-file-access](../detections/behaviors/sf-credential-file-access.kql) |
| User account or administrator group changed | Medium | [sf-account-administration](../detections/behaviors/sf-account-administration.kql) |
| Service installation command executed | Medium | [sf-service-install-command](../detections/behaviors/sf-service-install-command.kql) |
| Sensitive file collection activity | Medium | [sf-sensitive-file-collection](../detections/behaviors/sf-sensitive-file-collection.kql) |
| Directory and cloud resource enumeration | Low | [sf-cloud-resource-enumeration](../detections/behaviors/sf-cloud-resource-enumeration.kql) |
| Large outbound data transfer | Medium | [sf-outbound-data-transfer](../detections/behaviors/sf-outbound-data-transfer.kql) |
| Repeated encoded-looking TXT DNS requests | Medium | [sf-repeated-txt-dns](../detections/behaviors/sf-repeated-txt-dns.kql) |
| Suspicious command and script interpreter activity | Medium | [sf-script-execution](../detections/behaviors/sf-script-execution.kql) |
| Recovery and shadow-copy deletion commands | High | [sf-recovery-tampering](../detections/behaviors/sf-recovery-tampering.kql) |
| High-volume file encryption indicators | High | [sf-file-encryption](../detections/behaviors/sf-file-encryption.kql) |
| Security-sensitive registry changes | Medium | [sf-security-registry-change](../detections/behaviors/sf-security-registry-change.kql) |
| Potential misuse of valid account credentials | Medium | [sf-remote-account-use](../detections/behaviors/sf-remote-account-use.kql) |
| Scheduled task creation and configuration changes | Medium | [sf-scheduled-task-change](../detections/behaviors/sf-scheduled-task-change.kql) |
| Process execution from logon autostart | Medium | [sf-logon-autostart](../detections/behaviors/sf-logon-autostart.kql) |
| Suspicious user account creation | Medium | [sf-account-created](../detections/behaviors/sf-account-created.kql) |

## Package mappings

The source scenario identifiers below are stable internal keys. The interactive menu uses friendly names.

### pack:S1

- Multiple MFA requests rejected
- Successful sign-in with reported identity risk
- Application permission consent granted
- Mailbox forwarding rule changed
- Privileged role activated

### pack:S2

- Local administrator group membership changed
- LSASS process access observed
- Windows service installed
- Windows Security log cleared

### pack:S3

- DevOps personal access token used
- Application credential changed
- Container application configuration write
- Burst of Key Vault secret reads
- Command execution requested in Kubernetes pod

### scenario:brute-force-lateral-movement

- Repeated authentication failures with successful account access
- RDP network access with remote authentication
- System and account discovery commands executed

### scenario:atomic-t1110-brute-force

- Repeated authentication failures with successful account access

### scenario:atomic-t1021-remote-services

- Remote service authentication

### scenario:credential-theft-privesc

- Credential dumping process indicators
- User account or administrator group changed
- Service installation command executed

### scenario:atomic-t1003-os-credential-dumping

- Credential dumping process indicators
- Sensitive credential file access

### scenario:data-exfiltration

- Sensitive file collection activity
- Directory and cloud resource enumeration
- Large outbound data transfer
- Repeated encoded-looking TXT DNS requests

### scenario:atomic-t1005-data-from-local-system

- Sensitive file collection activity

### scenario:ransomware-deployment

- Suspicious command and script interpreter activity
- Recovery and shadow-copy deletion commands
- High-volume file encryption indicators
- Security-sensitive registry changes

### scenario:atomic-t1059-command-and-scripting-interpreter

- Suspicious command and script interpreter activity

### scenario:atomic-t1486-data-encrypted-for-impact

- Recovery and shadow-copy deletion commands
- High-volume file encryption indicators

### scenario:atomic-t1547-boot-or-logon-autostart-execution

- Security-sensitive registry changes
- Process execution from logon autostart

### scenario:atomic-t1078-valid-accounts

- Potential misuse of valid account credentials

### scenario:atomic-t1053-scheduled-taskjob

- Scheduled task creation and configuration changes

### scenario:atomic-t1136-create-account

- Suspicious user account creation

## Operation

After a successful upload, accepting the detection question creates its missing rules. Yes remains saved for that package and workspace. Existing rules are not recreated or retuned. To apply a deliberate change to an installed definition, use the explicit UpdateExisting switch:

~~~powershell
pwsh -NoProfile -File ./scripts/Invoke-ScenarioDetectionRules.ps1 -ScenarioId 'pack:S2' -WorkspaceConfig ./config.json -PreviewOnly
pwsh -NoProfile -File ./scripts/Invoke-ScenarioDetectionRules.ps1 -ScenarioId 'pack:S2' -WorkspaceConfig ./config.json -UpdateExisting
~~~

Behavior rules group evidence by the upload run and exclude runs already represented in an indexed alert. Sentinel evaluates scheduled rules with a delay, so an overlapping evaluation can still produce a repeat alert before that index is visible. Incident grouping matches the rule, alert display name and RunId: repeated alerts for the same behavior and upload share an incident, while different behaviors and uploads stay separate. They remain available for future uploads instead of being replaced by new rule resources. The KQL carries the host, identity, source address, actions, evidence and recommended investigation steps.

These definitions validate the supplied schemas and telemetry. They are not measurements of production false-positive rates, and a table-name substitution alone does not establish production suitability. The original compact packs use curated stage fields; normalized scenarios use ASIM fields.

DNS type names and response-code aliases are normalized to the [Microsoft ASIM DNS table fields](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/asimdnsactivitylogs) before ingestion and query construction. Grouping uses [Sentinel selected custom details](https://learn.microsoft.com/en-us/azure/sentinel/create-analytics-rules#incident-settings).
