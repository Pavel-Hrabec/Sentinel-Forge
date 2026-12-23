# Investigating the six archive detections

Each title links to the standalone scheduled KQL. Azure stores source rows at submission time. Use the original UTC event times in the result to reconstruct the sequence. A match establishes a correlation. Actor intent, authorization and attribution to automation require investigation.

The two Entra queries share a role grant and a credential change. The sign-in query additionally requires successful use of the new key. The two web queries cover different stages on the same host. Treat those relationships as leads when scoping an incident.

## [IIS shell writes and executes matching executable](../detections/artex/iis-drop-execute.kql)

**High** — The same executable ran after an IIS-launched shell wrote it. Matching path and hash make a coincidental match unlikely. Verify any authorized deployment from the application pool.

An IIS worker launched a shell that wrote an executable. A process then ran the same path and SHA-1 within minutes. This can indicate a second payload on a web server. Check deployment records, the app pool identity, file reputation and child network connections.

Use Writer to join the shell process instance to the file writer and WriteReportId to locate the file event. Compare ExecutionParent and ExecutionAccount to the shell before attributing execution. The path and hash establish file identity.

| Investigation view | Fields |
|---|---|
| Sources | DeviceFileEvents, DeviceProcessEvents |
| Alert details | ShellAccount, ParentProcess, Shell, ShellPID, ExecutedFile, Path, SHA256, DeviceName, ShellAt, DropAt, ExecutedAt, ExecutionAccount, ExecutionPID, WriteReportId |
| Event columns | TimeGenerated, DeviceName, DeviceId, ShellAccount, ParentProcess, Shell, ShellPID, Writer, ShellAt, DropAt, ExecutedAt, ExecutedFile, Path, FileSize, SHA1, SHA256, ExecutionParent, ExecutionAccount, ExecutionPID, WriteReportId, HostName, DnsDomain, FileName, Directory, HashAlgorithm |
| Entities | Host (HostName, DnsDomain), File (FileName, Directory), FileHash (HashAlgorithm, SHA256) |

## [Repeated certificate issuance followed by PFX creation](../detections/artex/ca-issuance-pfx.kql)

**Medium** — Repeated enrollment may be legitimate. Host and time alone cannot link a certificate to a PFX file. Escalate if a fingerprint confirms unauthorized issuance or use.

Two distinct certificate requests from the same requester were each issued and followed within 30 seconds by a different PFX file on the requesting host. Check the template, subject, requester authorization and writer processes. Compare certificate fingerprints before attributing either file to an issuance. Legitimate enrollment jobs can produce this pattern.

Pivot on CA, Requester and each request ID in events 4886 and 4887. The first and second sets of file fields describe the two writes. The file hash identifies a PFX container. A certificate fingerprint is required for conclusive attribution.

| Investigation view | Fields |
|---|---|
| Sources | DeviceFileEvents, SecurityEvent |
| Alert details | CA, Requester, DeviceName, RequestId, NextRequest, ContainerPath, NextPath, Writer, WriterAccount, NextWriter, IssueAt, NextIssueAt, FileAt, NextFile, SHA256, NextSHA256 |
| Event columns | TimeGenerated, CA, Requester, DeviceName, DeviceId, RequestId, RequestAt, IssueAt, FileAt, ContainerPath, SHA256, Writer, WriterAccount, WriterPID, NextRequest, NextRequestAt, NextIssueAt, NextFile, NextPath, NextSHA256, NextWriter, NextWriterAccount, NextWriterPID, HostName, DnsDomain, FileName, Directory, SecondFileName, SecondDirectory |
| Entities | Host (HostName, DnsDomain), File (FileName, Directory), File (SecondFileName, SecondDirectory) |

## [Privileged Entra grant followed by successful new key use](../detections/artex/entra-privileged-new-key-use.kql)

**High** — The newly added key authenticated successfully within minutes of a permanent privileged grant. Planned rotation with a sign-in check is possible. Verify approval for both actions and review resource access.

After a permanent privileged grant and a new application credential, a service principal successfully used that exact key within minutes. Verify the grant recipient, key owner, originating IP and target resource. Review subsequent API activity and compare the sign-in with planned credential rotation.

Follow GrantCorrelation and CredentialCorrelation to the audit records. Compare CredentialIP with IPAddress at sign-in. AppId is the client application ID, AppObject is its directory object and ServicePrincipalId identifies the tenant service principal. ResultType 0 indicates success. Follow SignInCorrelation and ResourceDisplayName for downstream access.

| Investigation view | Fields |
|---|---|
| Sources | AADServicePrincipalSignInLogs, AuditLogs |
| Alert details | ActorUPN, ActorId, Grantee, Role, AppName, AppObject, KeyId, CredentialIP, IPAddress, AppId, ServicePrincipalId, ResourceDisplayName, GrantAt, AddedAt, SignInAt, SignInCorrelation |
| Event columns | TimeGenerated, Tenant, ActorId, ActorUPN, Grantee, GranteeId, Role, GrantAt, GrantCorrelation, AddedAt, AppObject, AppName, KeyId, CredentialIP, CredentialCorrelation, SignInAt, ServicePrincipalId, AppId, IPAddress, ResourceDisplayName, SignInCorrelation, UserAgent, ResultType |
| Entities | Account (ActorId, Tenant), IP (IPAddress) |

## [Azure VM Run Command followed by Active Directory database export](../detections/artex/vm-resource-export.kql)

**High** — A directory database copy was created on the targeted VM. Exposure could affect the entire domain. Verify authorized backup or domain controller provisioning and investigate file access immediately.

An Azure VM Run Command start coincided with a directory database export on that VM. The export process created the database file. Check the caller and source IP against change records, follow the Azure correlation ID to completion and verify backup authorization, process ancestry and file access. Timing alone cannot establish that the cloud operation launched the process.

The VM resource ID resolves the device through inventory. ExportProcess links the process to FileReportId on that device. The Azure event records a start. Verify final status with CorrelationId.

| Investigation view | Fields |
|---|---|
| Sources | AzureActivity, DeviceFileEvents, DeviceInfo, DeviceProcessEvents |
| Alert details | Caller, CallerIpAddress, DeviceName, CorrelationId, VmResourceId, ActivityStatusValue, AccountName, ParentProcess, ExportTool, DatabasePath, FileSize, SHA256, RunAt, ProcessAt, FileAt |
| Event columns | TimeGenerated, VmResourceId, DeviceId, DeviceName, Caller, CallerIpAddress, CorrelationId, OperationNameValue, ActivityStatusValue, RunAt, ProcessAt, FileAt, AccountName, LogonId, ParentProcess, ExportTool, ProcessId, ExportProcess, DatabasePath, FileSize, SHA256, FileReportId, HostName, DnsDomain, FileName, Directory |
| Entities | Host (HostName, DnsDomain), IP (CallerIpAddress), AzureResource (VmResourceId), File (FileName, Directory) |

## [Accepted upload linked to IIS worker shell execution](../detections/artex/iis-upload-execution.kql)

**Medium** — A shared worker can launch a shell for another request. Legitimate application tasks can also launch child processes. Escalate for a confirmed request-to-process trace or execution of a newly written payload.

The application accepted a server-side script. The same client requested its path successfully and the IIS worker that wrote the matching hash launched a shell. Investigate both requests, script contents, application identity and worker process tree. Verify the trusted proxy chain and any authorized deployment. The nearest request within ten seconds is shown. Confirm the request-to-process link from traces if the worker handled concurrent requests.

RequestId identifies script acceptance. TraceId identifies the nearest successful request before the shell. CandidateRequests counts distinct matching traces in the preceding ten seconds. Pivot on Worker and ShellInstance for exact process instances. Check the proxy source of ClientIP. Open the individual events for TraceId, RequestAt and ShellAt. A busy worker can generate many distinct values for each of those fields.

| Investigation view | Fields |
|---|---|
| Sources | ApplicationHttpRequests_CL, ApplicationUploadAudit_CL, DeviceFileEvents, DeviceProcessEvents |
| Alert details | ClientIP, Host, WebPath, ScriptPath, SHA256, Worker, Shell, ShellPID, AccountName, Method, Status, RequestId, AcceptedAt, FileAt, CandidateRequests |
| Event columns | TimeGenerated, Host, DeviceId, ClientIP, WebPath, RequestId, TraceId, Method, Status, UserAgent, ScriptPath, FileSize, SHA256, Worker, AccountName, ParentProcess, Shell, ShellPID, ShellInstance, CandidateRequests, AcceptedAt, FileAt, RequestAt, ShellAt, HostName, DnsDomain, FileName, Directory, HashAlgorithm |
| Entities | Host (HostName, DnsDomain), IP (ClientIP), File (FileName, Directory), FileHash (HashAlgorithm, SHA256) |

## [Permanent Entra admin grant followed by app credential addition](../detections/artex/entra-privilege-credential.kql)

**Medium** — The actor links the two changes, but the rule does not establish key use. An approved administration window can include both operations. Escalate for an unauthorized grant or successful use of the new key.

The same actor made a permanent privileged role grant outside PIM and added a new application credential within 10 minutes. This can create persistent access. Verify the grant recipient and approvals, compare the application owner and key rotation schedule, and search service principal sign-ins for the new key.

Compare ActorId with GranteeId to distinguish self-grants from changes made for other accounts. AppObject identifies the application object. KeyId identifies the added credential. CredentialAuditId on the alert holds CredentialCorrelation from the event.

| Investigation view | Fields |
|---|---|
| Sources | AuditLogs |
| Alert details | ActorUPN, ActorId, Grantee, GranteeId, Role, AppName, AppObject, KeyId, CredentialIP, GrantAt, AddedAt, GrantCorrelation, CredentialAuditId |
| Event columns | TimeGenerated, Tenant, ActorId, ActorUPN, Grantee, GranteeId, Role, GrantAt, GrantCorrelation, AddedAt, AppObject, AppName, KeyId, CredentialIP, CredentialCorrelation |
| Entities | Account (ActorId, Tenant), IP (CredentialIP) |

## Source requirements

The IIS request rule expects the application acceptance audit and HTTP request tables to expose a proxy-validated TrustedClientIP, original trace identifiers and script hash. Validate forwarded client addresses at the trusted ingress. The endpoint rules require process instance IDs and file telemetry. The directory rules require Entra audit target arrays and, for key use, service principal sign-in logs. Check each connector schema and expected activity before production use.

## Archive event selectors

Every time is UTC on December 6, 2026. DeviceInfo uses the last matching inventory record before the cloud operation.

| Use case | Table and source event time |
|---|---|
| IIS shell writes and executes matching executable | DeviceProcessEvents at 19:41:42.6631336Z, DeviceFileEvents at 19:41:42.7035559Z, DeviceProcessEvents at 19:41:42.7216313Z |
| Repeated certificate issuance followed by PFX creation | SecurityEvent at 21:00:53.731254Z, SecurityEvent at 21:00:53.765214Z, DeviceFileEvents at 21:00:59.1805052Z, SecurityEvent at 21:02:28.643143Z, SecurityEvent at 21:02:28.702907Z, DeviceFileEvents at 21:02:34.0451263Z |
| Privileged Entra grant followed by successful new key use | AuditLogs at 23:22:58.879816Z, AuditLogs at 23:24:43.333444Z, AADServicePrincipalSignInLogs at 23:25:13.934616Z |
| Azure VM Run Command followed by Active Directory database export | DeviceInfo before 20:24:53.039901Z, AzureActivity at 20:24:53.039901Z, DeviceProcessEvents at 20:25:02.3438693Z, DeviceFileEvents at 20:25:13.7783268Z |
| Accepted upload linked to IIS worker shell execution | MizanUpload at 19:38:50Z, DeviceFileEvents at 19:38:50.6374887Z, MizanIIS at 19:39:24Z, DeviceProcessEvents at 19:39:29.8194748Z |
| Permanent Entra admin grant followed by app credential addition | AuditLogs at 23:22:58.879816Z, AuditLogs at 23:24:43.333444Z |
