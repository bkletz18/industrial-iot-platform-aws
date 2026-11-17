# Industrial IoT Platform on AWS

Real-time monitoring, alerting and long-term storage for factory sensor data, built with Terraform on AWS. It keeps data safe through plant internet outages using store-and-forward edge gateways.

**Background:** I spent two years supporting industrial historian systems at Canary Labs for customers in regulated industries. This project is the cloud-native version of that problem.

![Grafana plant overview dashboard](docs/grafana-dashboard.png)

**Demo video:** coming soon

## The problem

A manufacturer runs three plants. Each one has an on-site historian, and none of them can see the others. The business wants:

- **One real-time view** of every plant's equipment
- **Alerts** when a reading goes out of range
- **Compliant long-term storage** of raw readings, queryable later
- **No data loss** when a plant's internet link drops, which happens regularly

## Architecture

```mermaid
flowchart LR
    subgraph Plant["Each plant (x3, Docker Compose)"]
        SIM["OPC UA simulator<br/>pumps, compressors, tanks"]
        GW["Edge gateway<br/>SQLite store-and-forward"]
        SIM -- "OPC UA (plant network, no internet)" --> GW
    end

    subgraph AWS["AWS (us-east-1)"]
        IOT["AWS IoT Core<br/>per-device X.509 certs"]
        RULE["IoT Rule"]
        KDS["Kinesis Data Stream"]
        WRITER["Lambda: Influx writer"]
        ALERT["Lambda: alerter"]
        INFLUX[("Timestream for InfluxDB")]
        GRAF["Grafana on ECS Fargate<br/>behind IP-restricted ALB"]
        SNS["SNS"]
        FH["Amazon Data Firehose"]
        S3[("S3 data lake")]
        GLUE["Glue Data Catalog"]
        ATH["Athena"]
        KMS{{"One KMS key encrypts<br/>Kinesis, Firehose, S3, SNS"}}
    end

    GW -- "MQTT over TLS (QoS 1)" --> IOT --> RULE
    RULE --> KDS
    KDS --> WRITER --> INFLUX --> GRAF
    KDS --> ALERT --> SNS --> EMAIL["Email"]
    RULE --> FH --> S3 --> GLUE --> ATH
```

**Hot path:** the gateway sends a reading to IoT Core, which passes it to Kinesis, then the writer Lambda, InfluxDB and finally Grafana. Dashboards update within seconds.
**Cold path:** the IoT rule also sends every reading to Amazon Data Firehose, which writes date-partitioned JSON into the S3 lake. Glue and Athena make that data queryable with SQL.
**Alerts:** a second Lambda reads the same Kinesis stream, checks thresholds and sensor quality, and sends one SNS email per batch.

## Components

| Service | What it does here | Terraform |
|---|---|---|
| AWS IoT Core | One thing, X.509 certificate and scoped policy per plant gateway | [iot.tf](terraform/iot.tf) |
| IoT Rule | Adds `site` and `ingest_ts`, fans out to Kinesis and Firehose, logs failed actions | [streaming.tf](terraform/streaming.tf) |
| Kinesis Data Streams | Buffers telemetry for the two real-time consumers | [streaming.tf](terraform/streaming.tf) |
| Lambda (Influx writer) | Batches Kinesis records into InfluxDB points, timestamped at the source | [influx_writer.tf](terraform/influx_writer.tf) |
| Timestream for InfluxDB | Time-series store behind the dashboards (private subnets) | [datastore.tf](terraform/datastore.tf) |
| Lambda (setup) | Runs once at apply time to create Grafana's read-only InfluxDB token | [grafana_influx.tf](terraform/grafana_influx.tf) |
| ECS Fargate + ALB | Runs Grafana with the datasource and dashboard provisioned from code | [grafana.tf](terraform/grafana.tf) |
| Lambda (alerter) + SNS | Threshold and sensor-quality checks; one email summary per batch | [alerting.tf](terraform/alerting.tf) |
| Amazon Data Firehose | Writes raw JSON to S3, partitioned by `year/month/day` | [streaming.tf](terraform/streaming.tf) |
| S3 | Data lake and Athena results. KMS-encrypted, versioned, moved to Glacier after 90 days | [modules/secure-bucket](terraform/modules/secure-bucket) |
| Glue + Athena | Table with partition projection, a workgroup with a 1 GB per-query scan limit, saved queries | [analytics.tf](terraform/analytics.tf) |
| Secrets Manager | InfluxDB credentials, Grafana admin password, Grafana's read-only token | [datastore.tf](terraform/datastore.tf), [grafana.tf](terraform/grafana.tf) |
| KMS + IAM | One customer-managed key; one least-privilege role per component | [security.tf](terraform/security.tf) |
| VPC | Public and private subnets in 2 AZs, S3 gateway endpoint, deny-all default security group | [modules/vpc](terraform/modules/vpc) |
| State and CI access | S3 state bucket (native locking), GitHub OIDC provider and a read-only plan role | [bootstrap/](terraform/bootstrap) |

## Key design decisions

| Decision | Why | Trade-off |
|---|---|---|
| **Hot path (InfluxDB) and cold path (S3 + Athena)** | Dashboards need fast recent data. Compliance needs cheap, long-lived raw data. One store can't do both well. | Two copies of the data and two schemas to keep in sync |
| **Event time (`source_ts`) over ingestion time** | The gateway stamps each reading when it's measured. Points replayed after an outage land at the right time in Grafana, not in a spike at reconnect time. `ingest_ts` is kept alongside for latency measurement. | Depends on gateway clocks being correct |
| **IoT policy variables** | `${iot:Connection.Thing.ThingName}` and `${iot:Connection.Thing.Attributes[site]}` mean each certificate can connect only as its own thing and publish only under `plant/<its site>/...`. A compromised plant-a gateway can't send data as plant-b. | Topic structure is now part of the security model |
| **Grafana in public subnets behind an IP-restricted ALB, no NAT Gateway** | The task needs outbound internet to pull its image. A NAT Gateway costs about $32/month on its own. Inbound traffic to the task is allowed only from the ALB, and the ALB only from my IP. | The task has a public IP; production would use NAT or private ECR |
| **Plan-only CI with GitHub OIDC** | No long-lived AWS keys in GitHub. The role trusts only this repo, has `ReadOnlyAccess` plus state-bucket access, and can't change infrastructure. | Applies still run locally |
| **Timestream for InfluxDB** | Timestream for LiveAnalytics stopped accepting new customers in June 2025. Managed InfluxDB also works with Grafana's built-in datasource. | Billed per instance-hour, so it's the largest cost line |
| **`force_destroy` is opt-in per environment** | The secure-bucket module defaults to `force_destroy = false`, so `terraform destroy` fails on a bucket that still holds data. That protects lake data in production. Dev sets `force_destroy_buckets = true` in `dev.tfvars`, so a single command tears it down. | A dev destroy deletes all lake data and every version, permanently |
| **Credentials in Secrets Manager, read-only token for Grafana** | The writer reads the admin credentials at cold start. Grafana gets a token that can only read the telemetry bucket, created by a setup Lambda during `terraform apply`. No secret is in code or in a task definition. | One extra Lambda and secret |

## Results

All numbers were measured on the running system with three simulated plants.

| Metric | Result |
|---|---|
| Latency, sensor to InfluxDB | **3.7 s average, 6.6 s p95.** Mostly the Lambda's 5-second batching window. |
| Sustained throughput | **17.9 msg/s**, with flat iterator age, 0 Lambda errors and 0 Kinesis throttling. The gateway is the limit: it waits for an acknowledgement for each message. |
| Outage test | I cut plant-a's network for **181 s**. **418 readings were buffered and 418 replayed**, and the backlog drained **62 s** after reconnect. Athena showed every plant-a asset in every minute, including the outage window. |
| Duplicates | At-least-once delivery produced **8 duplicates** at the cut. They're harmless because InfluxDB overwrites identical points. |
| Cost | About **$0.28/hour**, or about $200/month if run 24/7. InfluxDB is about 43% of that. |

**Known limitation:** replay runs inside the polling loop, so right after reconnect there's a pause of about 16 s in new readings while the backlog sends. The planned fix is a background replay task, so live readings and the backlog are sent at the same time.

## Lessons from operating it

**A KMS change silently broke about 80% of Firehose deliveries.** After I switched Firehose to the customer-managed key, most records stopped reaching S3. Nothing failed loudly, because an IoT rule action that fails just drops the message. The cause was that the IoT rule's role had `kms:GenerateDataKey` but not the other key permissions Firehose checks for the caller.

I fixed it in two parts:
1. I gave the role the full set of encrypt permissions, scoped to that one key ARN.
2. I added an **IoT rule error action** that logs failed actions to CloudWatch, so the next failure like this is visible right away.

What I took from it: every pipeline stage needs a place where its failures show up.

**CI couldn't assume its AWS role after I moved repositories.** The plan job failed with `Not authorized to perform sts:AssumeRoleWithWebIdentity`, even though I had updated the trust policy to the new repo name. CloudTrail's failed `AssumeRoleWithWebIdentity` events showed the subject GitHub actually sent: `repo:bkletz18@112676159/industrial-iot-platform-aws@1460824561:pull_request`. The repo uses GitHub's immutable subject format, which includes the owner and repo IDs, so a name-based pattern can never match. I changed the trust policy to the immutable subject. That's also safer, because a repo recreated under the same name can't reuse the IDs. What I took from it: when an OIDC trust fails, read the claim AWS received in CloudTrail instead of guessing.

## Security

- **Encryption:**
  - One customer-managed KMS key, with rotation on, encrypts Kinesis, Firehose, the S3 lake, Athena results and SNS.
  - Devices connect with mutual TLS using per-device certificates.
  - InfluxDB is reached over HTTPS.
- **Least-privilege IAM:**
  - Each component has its own role, scoped to specific stream, bucket, key, secret and log-group ARNs. The one exception is deliberate: the setup Lambda shares the writer's role, because both authenticate to InfluxDB the same way (the same Secrets Manager credentials and VPC access).
  - The only `*` resource is `kinesis:ListStreams`, which can't be scoped.
- **Network isolation:**
  - InfluxDB and the Lambdas run in private subnets with no internet route. They reach Secrets Manager through an interface endpoint and S3 through a gateway endpoint.
  - InfluxDB accepts traffic only from the Lambda and Grafana security groups.
  - The VPC's default security group denies everything.
- **Secrets:**
  - Passwords and tokens are generated by Terraform or the setup Lambda and stored in Secrets Manager.
  - Device private keys and personal values (`*.auto.tfvars`, `backend.hcl`, `edge/.env`) are gitignored.
- **Scanning:** every PR runs `terraform fmt`, `validate`, `tflint` and [Checkov](https://www.checkov.io/). The build fails on any Checkov finding unless it's fixed or skipped with a written reason in the resource (`#checkov:skip=<ID>:<reason>`).

### Security scan decisions

Current result: **0 failed, 315 passed, 53 skipped.**

| Category | Skips | Representative reason |
|---|---|---|
| Lambda hardening (code signing, reserved concurrency, X-Ray, CMK for env vars, DLQ, VPC for the alerter) | 16 | The account's Lambda concurrency quota is too low to allow any reserved concurrency. |
| CloudWatch log groups (CMK encryption, 1-year retention) | 8 | 7-day retention keeps dev log cost low. CMK encryption needs a logs grant in the KMS key policy (planned). |
| S3 (cross-region replication, event notifications, state bucket lifecycle and SSE-S3) | 8 | The state bucket uses SSE-S3 so it doesn't depend on a KMS key created by the stack whose state it holds. |
| Logging and monitoring cost (S3 and ALB access logs, VPC flow logs, Container Insights) | 6 | Access logs need extra buckets and cost that a dev demo doesn't justify. Planned for production. |
| ALB edge (HTTPS, TLS policy, WAF, deletion protection) | 6 | HTTPS needs a domain and an ACM certificate. Access is restricted to a single admin IP instead. |
| KMS key policy and secrets (explicit key policy, CMK for secrets, rotation) | 5 | Secrets use the AWS managed key. Moving to the CMK is planned together with the key policy work. |
| Public IPs (Grafana task, public subnets) | 2 | The Grafana task needs a public IP to pull its image without a NAT Gateway. Inbound traffic is limited to the ALB. |
| False positives / not applicable | 2 | The InfluxDB security group is attached through `aws_timestreaminfluxdb_db_instance`, which Checkov doesn't recognize. |

## How to deploy

**Prerequisites:** an AWS account, Terraform ≥ 1.10, the AWS CLI, Python 3.12, Docker with Compose, and a bash shell (Git Bash works on Windows).

1. **Bootstrap the state bucket and CI role.** This runs once and uses local state.
   ```bash
   cd terraform/bootstrap
   gh api repos/<owner>/<repo>/actions/oidc/customization/sub   # if you forked: note sub_claim_prefix
   terraform init && terraform apply -var 'github_oidc_subject=<sub_claim_prefix>'
   terraform output                    # tfstate_bucket_name, github_plan_role_arn
   ```
2. **Set GitHub Actions settings** (Settings → Secrets and variables → Actions). Personal values are **secrets**, so Actions masks them as `***` in job logs. Repository variables are printed in plain text.

   | Name | Type | Value |
   |---|---|---|
   | `AWS_ROLE_ARN` | Variable | `github_plan_role_arn` from step 1 |
   | `TF_STATE_BUCKET` | Variable | `tfstate_bucket_name` from step 1 |
   | `TF_ALERT_EMAIL` | Secret | Email address for alerts |
   | `TF_MY_IP_CIDR` | Secret | IP allowed to reach Grafana, e.g. `203.0.113.10/32` |

3. **Add your personal values.** These files are gitignored.
   ```bash
   cd terraform
   cp backend.hcl.example backend.hcl            # set the bucket name from step 1
   cat > personal.auto.tfvars <<'EOF'
   alert_email = "you@example.com"
   my_ip_cidr  = "203.0.113.10/32"
   EOF
   ```
4. **Build the Lambda package** (it bundles `influxdb-client`):
   ```bash
   bash ../lambdas/influx_writer/build.sh
   ```
5. **Deploy.** This takes about 20 minutes, most of it creating InfluxDB.
   ```bash
   terraform init -backend-config=backend.hcl
   terraform apply -var-file=dev.tfvars
   terraform output grafana_url
   terraform output -raw grafana_admin_password   # user: admin
   ```
   Confirm the SNS subscription email to start receiving alerts.
6. **Start the edge stack.** `terraform apply` writes each gateway's certificate and key to `edge/certs/<plant>/`.
   ```bash
   cd ../edge
   curl -o certs/AmazonRootCA1.pem https://www.amazontrust.com/repository/AmazonRootCA1.pem
   cp .env.example .env                           # set IOT_ENDPOINT from: terraform output -raw iot_endpoint
   docker compose up -d --build
   ```
   In Grafana, open **Dashboards → Plants → Plant Overview**.
7. **Destroy** when you're done, because InfluxDB is billed hourly:
   ```bash
   docker compose down
   cd ../terraform && terraform destroy -var-file=dev.tfvars
   ```
   `dev.tfvars` sets `force_destroy_buckets = true`, so destroy also empties the S3 buckets, **including every object version**. Copy anything you want to keep first, e.g. `aws s3 sync s3://<lake bucket> ./lake-backup`. Without that setting, destroy stops with `BucketNotEmpty`, which is the intended protection for production.

## What I'd do in production

- **HTTPS** on the ALB with an ACM certificate and a domain, plus AWS WAF, and Grafana sign-in through SSO.
- **No public IPs:** move Grafana to private subnets and pull its image through a NAT Gateway or a private ECR mirror with VPC endpoints.
- **Multi-AZ InfluxDB** and a tested restore process.
- **Background replay** in the gateway, so reconnecting doesn't pause live readings. Pipelined QoS 1 publishes, instead of waiting for each acknowledgement, to raise throughput.
- **Parquet conversion** in Firehose for cheaper, faster Athena queries.
- **An apply pipeline with manual approval**, separate from the plan-only role, plus separate dev and prod state.
- **An explicit KMS key policy**, so log groups and secrets can use the customer-managed key, plus secret rotation.
- **Failure handling on the Kinesis consumers:** bisect on error, an on-failure destination, and skipping malformed records, so one bad message can't stall a shard.
- **VPC flow logs, access logs and Container Insights**, with 1-year log retention.
