# Infrastructure-as-Code for ist-triage-soc2 (only). Closes the "no IaC"
# gap noted in docs/backup-disaster-recovery-plan.md. Deliberately scoped to
# resources unique to soc2 - it does NOT declare the shared Cloud SQL
# instance (ist-triage-postgres-uat), which also hosts the live demo
# database, since managing a shared resource under one environment's IaC
# risks an accidental `terraform destroy`/drift-correction affecting the
# other environment. The database *inside* that instance (ist_triage_soc2)
# and the Secret Manager secret are soc2-specific and safe to declare here.
#
# This file was built by reading the real, live configuration (via `gcloud
# run services describe`, `gcloud sql databases describe`, etc.) and
# importing each resource with `terraform import`, then confirmed with
# `terraform plan` showing zero diff - it describes actual current state,
# not an aspirational target.

terraform {
  required_version = "~> 1.14.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }

  # Remote state (IS.07): previously local-only, which meant no CI identity
  # could ever safely run `terraform plan` (no shared state, no locking).
  # This bucket also has object versioning enabled, so a bad state write is
  # recoverable. State-locking is GCS's native lock-on-write behavior for
  # this backend - Terraform refuses a concurrent plan/apply against a
  # locked state file.
  backend "gcs" {
    bucket = "triage-502706-terraform-state"
    prefix = "soc2"
  }
}

provider "google" {
  project = "triage-502706"
  region  = "me-central1"
}

data "google_sql_database_instance" "shared" {
  name = "ist-triage-postgres-uat"
}

# Receiving dataset for GCP's standard billing export (NFR-134 cost
# visibility). Creating the dataset is API/Terraform-able; linking it as
# the billing account's export destination is NOT - GCP only exposes that
# one step through the Cloud Billing Console UI (Billing > Billing export),
# requiring the billing account admin to click "Edit settings" once. This
# resource prepares the destination so that one remaining manual step is
# all that's needed - see docs/cost-visibility-setup.md.
resource "google_bigquery_dataset" "billing_export" {
  dataset_id  = "billing_export"
  location    = "me-central1"
  description = "GCP billing export destination for cost visibility (NFR-134)"
}

# Long-term log archive (NFR-127) - a durable copy alongside Cloud
# Logging's own default (shorter) retention window.
resource "google_storage_bucket" "log_archive" {
  name                        = "triage-502706-log-archive"
  location                    = "me-central1"
  uniform_bucket_level_access = true

  lifecycle_rule {
    condition {
      age = 365
    }
    action {
      type = "Delete"
    }
  }
}

resource "google_logging_project_sink" "triage_log_archive" {
  name        = "ist-triage-log-archive"
  destination = "storage.googleapis.com/${google_storage_bucket.log_archive.name}"
  filter      = "resource.type=\"cloud_run_revision\" AND (resource.labels.service_name=\"ist-triage-demo\" OR resource.labels.service_name=\"ist-triage-soc2\")"
}

resource "google_storage_bucket_iam_member" "log_archive_writer" {
  bucket = google_storage_bucket.log_archive.name
  role   = "roles/storage.objectCreator"
  member = google_logging_project_sink.triage_log_archive.writer_identity
}

resource "google_sql_database" "soc2" {
  name     = "ist_triage_soc2"
  instance = data.google_sql_database_instance.shared.name
}

# Pub/Sub topic Secret Manager notifies when a secret's rotation reminder
# fires (NFR-182: secrets rotation). Notification only, not automated
# rotation - GCP has no generic auto-rotation mechanism for arbitrary
# secret values; this creates the reminder infrastructure so a rotation is
# never simply forgotten, without pretending rotation itself is automated.
resource "google_pubsub_topic" "secret_rotation_notifications" {
  name = "secret-rotation-notifications"
}

resource "google_pubsub_topic_iam_member" "secret_manager_publisher" {
  topic  = google_pubsub_topic.secret_rotation_notifications.name
  role   = "roles/pubsub.publisher"
  member = "serviceAccount:service-1096520215793@gcp-sa-secretmanager.iam.gserviceaccount.com"
}

resource "google_secret_manager_secret" "soc2_database_url" {
  secret_id = "ist-triage-soc2-database-url"

  replication {
    auto {}
  }

  rotation {
    rotation_period    = "7776000s" # 90 days
    next_rotation_time = "2026-11-02T09:04:23Z"
  }
  topics {
    name = google_pubsub_topic.secret_rotation_notifications.id
  }

  # GCP advances next_rotation_time each time an out-of-band manual rotation
  # happens, permanently diverging from this static config value. See
  # docs/operations/infrastructure-drift-detection-runbook.md.
  lifecycle {
    ignore_changes = [rotation[0].next_rotation_time]
  }
}

# Discovered during this remediation pass: ist-triage-soc2 previously had NO
# AUTH_JWT_SECRET/AUDIT_HMAC_SECRET set at all, silently running on the
# hardcoded fallback values in src/middleware/auth.ts / src/services/
# safetyKernel.ts (unenforced because MOCK_MODE=true skips the required-env
# check in assertRuntimeConfiguration). Fixed 2026-08-04 with real generated
# secrets.
resource "google_secret_manager_secret" "soc2_auth_jwt_secret" {
  secret_id = "ist-triage-soc2-auth-jwt-secret"

  replication {
    auto {}
  }

  rotation {
    rotation_period    = "7776000s" # 90 days
    next_rotation_time = "2026-11-02T09:04:23Z"
  }
  topics {
    name = google_pubsub_topic.secret_rotation_notifications.id
  }

  # GCP advances next_rotation_time each time an out-of-band manual rotation
  # happens, permanently diverging from this static config value. See
  # docs/operations/infrastructure-drift-detection-runbook.md.
  lifecycle {
    ignore_changes = [rotation[0].next_rotation_time]
  }
}

resource "google_secret_manager_secret" "soc2_audit_hmac_secret" {
  secret_id = "ist-triage-soc2-audit-hmac-secret"

  replication {
    auto {}
  }

  rotation {
    rotation_period    = "7776000s" # 90 days
    next_rotation_time = "2026-11-02T09:04:23Z"
  }
  topics {
    name = google_pubsub_topic.secret_rotation_notifications.id
  }

  # GCP advances next_rotation_time each time an out-of-band manual rotation
  # happens, permanently diverging from this static config value. See
  # docs/operations/infrastructure-drift-detection-runbook.md.
  lifecycle {
    ignore_changes = [rotation[0].next_rotation_time]
  }
}

resource "google_cloud_run_v2_service" "soc2" {
  name     = "ist-triage-soc2"
  location = "me-central1"

  template {
    # CSQ IS.66 least-privilege cutover (2026-08-06): switched from the
    # broad default Compute Engine service account (project-wide
    # roles/editor) to the dedicated, narrowly-scoped runtime identity
    # (roles/cloudsql.client + secretmanager.secretAccessor on only this
    # service's 3 real secrets - see terraform/least_privilege_runtime.tf).
    # Cut over via a 0%-traffic canary revision, validated (health check,
    # DB connectivity via a real login attempt, zero PERMISSION_DENIED/
    # error-severity log entries), then promoted to 100% traffic - see
    # docs/operations/runtime-service-account-cutover-runbook.md for the
    # full evidence trail.
    service_account = data.google_service_account.cloudrun_runtime.email

    scaling {
      max_instance_count = 20
    }

    containers {
      image = "me-central1-docker.pkg.dev/triage-502706/ist-triage-repo/ist-triage-release@sha256:03d84becba885cd61307481535f1ac0f4eb63bb6be32a1b3da00d1a7fa70305f"

      env {
        name  = "NODE_ENV"
        value = "production"
      }
      env {
        name  = "MOCK_MODE"
        value = "true"
      }
      env {
        name  = "QUEUE_DB_PERSISTENCE"
        value = "true"
      }
      env {
        name  = "SIMULATE_INCOMING_CALLS"
        value = "false"
      }
      env {
        name  = "APP_ENVIRONMENT"
        value = "demo"
      }
      env {
        name  = "APP_DATA_PROFILE"
        value = "synthetic"
      }
      env {
        name  = "APP_ENVIRONMENT_BANNER_VISIBLE"
        value = "true"
      }
      env {
        name  = "APP_ENVIRONMENT_LABEL"
        value = "SOC2-STAGING"
      }
      env {
        name  = "APP_ENVIRONMENT_DESCRIPTION"
        value = "SOC2 remediation staging environment. Synthetic records only. No PHI."
      }
      env {
        name  = "CLINICAL_CONTENT_SOURCE"
        value = "stcc-licensed"
      }
      env {
        name  = "SESSION_DB_PERSISTENCE"
        value = "true"
      }
      env {
        name = "DATABASE_URL"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.soc2_database_url.secret_id
            version = "latest"
          }
        }
      }
      env {
        name = "AUTH_JWT_SECRET"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.soc2_auth_jwt_secret.secret_id
            version = "latest"
          }
        }
      }
      env {
        name = "AUDIT_HMAC_SECRET"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.soc2_audit_hmac_secret.secret_id
            version = "latest"
          }
        }
      }
      env {
        name  = "MFA_MANDATORY"
        value = "true"
      }
      env {
        name  = "MFA_DB_PERSISTENCE"
        value = "true"
      }
      env {
        name  = "AUDIT_EVENT_DB_PERSISTENCE"
        value = "true"
      }
      env {
        name  = "ROLE_PERMISSION_DB_PERSISTENCE"
        value = "true"
      }
      env {
        name  = "REVEAL_WORKFLOW_DB_PERSISTENCE"
        value = "true"
      }
      env {
        name  = "REVEAL_ANOMALY_DB_PERSISTENCE"
        value = "true"
      }
      env {
        name  = "PRIVACY_NOTIFICATION_ENABLED"
        value = "false"
      }
      env {
        name  = "PRIVACY_NOTIFICATION_DRY_RUN"
        value = "true"
      }

      volume_mounts {
        name       = "cloudsql"
        mount_path = "/cloudsql"
      }

      resources {
        cpu_idle          = true
        startup_cpu_boost = true
      }
    }

    volumes {
      name = "cloudsql"
      cloud_sql_instance {
        instances = [data.google_sql_database_instance.shared.connection_name]
      }
    }
  }

  # client/client_version/the template's revision name are set by whichever
  # tool last deployed (gcloud CLI vs Terraform) - not meaningful config
  # drift, so they're excluded from plan/apply diffing rather than fought
  # over between deploy paths. labels/env additions below are the CI/CD
  # release pipeline stamping build metadata (cloud-build-id, control,
  # git-sha, release, APP_GIT_SHA, APP_BUILD_ID, and other runtime config
  # vars) directly at deploy time - not declared here, so also excluded.
  # See docs/operations/infrastructure-drift-detection-runbook.md.
  lifecycle {
    ignore_changes = [
      client,
      client_version,
      template[0].revision,
      template[0].labels,
      template[0].containers[0].env,
    ]
  }
}

# --- Scheduled operational jobs (R-04/R-09/R-10) ---
# Both jobs reuse the same soc2 image, overriding command/args to run a
# specific script instead of starting the server. Declared here (rather
# than left as gcloud-only state) for the same reason every other piece of
# this session's infra is in Terraform - a `terraform plan` zero-diff is
# objective proof the config matches reality.
resource "google_cloud_run_v2_job" "purge_expired_queue_data" {
  name     = "purge-expired-queue-data-soc2"
  location = "me-central1"

  template {
    template {
      service_account = data.google_service_account.cloudrun_runtime.email
      max_retries     = 1
      timeout         = "600s"

      containers {
        image   = "me-central1-docker.pkg.dev/triage-502706/ist-triage-repo/ist-triage-release@sha256:0dfd950a6e360699107dc5250b3b02bfdb68567c1fbaeab2a16e7094177b5856"
        command = ["node"]
        args    = ["dist/scripts/purgeExpiredQueueData.js"]

        env {
          name = "DATABASE_URL"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.soc2_database_url.secret_id
              version = "latest"
            }
          }
        }

        volume_mounts {
          name       = "cloudsql"
          mount_path = "/cloudsql"
        }
      }

      volumes {
        name = "cloudsql"
        cloud_sql_instance {
          instances = [data.google_sql_database_instance.shared.connection_name]
        }
      }
    }
  }

  # labels/env are CI/CD release-pipeline build metadata stamped directly at
  # deploy time, not declared here. See
  # docs/operations/infrastructure-drift-detection-runbook.md.
  lifecycle {
    ignore_changes = [
      client,
      client_version,
      template[0].labels,
      template[0].template[0].containers[0].env,
    ]
  }
}

resource "google_cloud_run_v2_job" "access_entitlement_review" {
  name     = "access-entitlement-review-soc2"
  location = "me-central1"

  template {
    template {
      service_account = data.google_service_account.cloudrun_runtime.email
      max_retries     = 1
      timeout         = "300s"

      containers {
        image   = "me-central1-docker.pkg.dev/triage-502706/ist-triage-repo/ist-triage-soc2:access-review-certify-20260804"
        command = ["node"]
        args    = ["scripts/accessEntitlementReview.mjs", "https://triagedsoc2.irisstar.tech"]

        env {
          name = "DATABASE_URL"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.soc2_database_url.secret_id
              version = "latest"
            }
          }
        }

        volume_mounts {
          name       = "cloudsql"
          mount_path = "/cloudsql"
        }
      }

      volumes {
        name = "cloudsql"
        cloud_sql_instance {
          instances = [data.google_sql_database_instance.shared.connection_name]
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [client, client_version]
  }
}

resource "google_cloud_run_v2_job" "fulfill_privacy_requests" {
  name     = "fulfill-privacy-requests-soc2"
  location = "me-central1"

  template {
    template {
      service_account = data.google_service_account.cloudrun_runtime.email
      max_retries     = 1
      timeout         = "300s"

      containers {
        image   = "me-central1-docker.pkg.dev/triage-502706/ist-triage-repo/ist-triage-release@sha256:0dfd950a6e360699107dc5250b3b02bfdb68567c1fbaeab2a16e7094177b5856"
        command = ["node"]
        args    = ["dist/scripts/fulfillPrivacyRequests.js"]

        env {
          name = "DATABASE_URL"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.soc2_database_url.secret_id
              version = "latest"
            }
          }
        }

        volume_mounts {
          name       = "cloudsql"
          mount_path = "/cloudsql"
        }
      }

      volumes {
        name = "cloudsql"
        cloud_sql_instance {
          instances = [data.google_sql_database_instance.shared.connection_name]
        }
      }
    }
  }

  # labels/env are CI/CD release-pipeline build metadata stamped directly at
  # deploy time, not declared here. See
  # docs/operations/infrastructure-drift-detection-runbook.md.
  lifecycle {
    ignore_changes = [
      client,
      client_version,
      template[0].labels,
      template[0].template[0].containers[0].env,
    ]
  }
}

# On-demand only (no Cloud Scheduler trigger) - DSAR requests arrive ad hoc,
# driven by a legal/compliance event, not a fixed cadence like the purge or
# access-review jobs above.
resource "google_cloud_run_v2_job_iam_member" "fulfill_privacy_requests_invoker" {
  name     = google_cloud_run_v2_job.fulfill_privacy_requests.name
  location = "me-central1"
  role     = "roles/run.invoker"
  member   = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}

resource "google_cloud_run_v2_job_iam_member" "purge_invoker" {
  name     = google_cloud_run_v2_job.purge_expired_queue_data.name
  location = "me-central1"
  role     = "roles/run.invoker"
  member   = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}

resource "google_cloud_run_v2_job_iam_member" "access_review_invoker" {
  name     = google_cloud_run_v2_job.access_entitlement_review.name
  location = "me-central1"
  role     = "roles/run.invoker"
  member   = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}

resource "google_cloud_scheduler_job" "purge_expired_queue_data_trigger" {
  name        = "purge-expired-queue-data-soc2-trigger"
  region      = "me-central1"
  schedule    = "0 3 * * 0"
  time_zone   = "Etc/UTC"
  description = "Weekly dry-run of the TriageQueueItem retention/purge script (NFR-067/068/069, R-10). Runs in DRY RUN mode only (--execute not passed) until a real retention period is formally approved - see docs/risk-register-2026-08-04.md R-10."

  retry_config {
    retry_count = 0
  }

  http_target {
    uri         = "https://me-central1-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/triage-502706/jobs/${google_cloud_run_v2_job.purge_expired_queue_data.name}:run"
    http_method = "POST"
    oauth_token {
      service_account_email = "1096520215793-compute@developer.gserviceaccount.com"
    }
  }
}

resource "google_cloud_scheduler_job" "access_entitlement_review_trigger" {
  name        = "access-entitlement-review-soc2-trigger"
  region      = "me-central1"
  schedule    = "0 4 1 1,4,7,10 *"
  time_zone   = "Etc/UTC"
  description = "Quarterly access-entitlement review report (NFR-036, CSQ IS.17-19, risk register R-09). Produces a report only - certification/sign-off remains a manual process."

  retry_config {
    retry_count = 0
  }

  http_target {
    uri         = "https://me-central1-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/triage-502706/jobs/${google_cloud_run_v2_job.access_entitlement_review.name}:run"
    http_method = "POST"
    oauth_token {
      service_account_email = "1096520215793-compute@developer.gserviceaccount.com"
    }
  }
}

resource "google_pubsub_topic" "restore_drill_reminders" {
  name = "restore-drill-reminders"
}

resource "google_pubsub_subscription" "restore_drill_reminders_pull" {
  name  = "restore-drill-reminders-pull"
  topic = google_pubsub_topic.restore_drill_reminders.name
}

resource "google_cloud_scheduler_job" "restore_drill_quarterly_reminder" {
  name        = "restore-drill-quarterly-reminder"
  region      = "me-central1"
  schedule    = "0 5 1 1,4,7,10 *"
  time_zone   = "Etc/UTC"
  description = "Quarterly reminder to re-run the backup restore drill (R-06) - a Pub/Sub notification, not an automated drill (the drill itself creates/destroys a real Cloud SQL clone and should stay a deliberate, supervised action)."

  retry_config {
    retry_count = 0
  }

  pubsub_target {
    topic_name = google_pubsub_topic.restore_drill_reminders.id
    data       = base64encode("{\"reminder\":\"Quarterly Cloud SQL PITR restore drill is due. See docs/restore-drill-2026-08-04.md for the procedure. Risk register R-06.\"}")
  }
}

# --- Weekly DAST probe + monthly SLI/SLO report (NFR-002/AI-002, NFR-189) ---
resource "google_cloud_run_v2_job" "dast_probe" {
  name     = "dast-probe-soc2"
  location = "me-central1"

  template {
    template {
      service_account = data.google_service_account.cloudrun_runtime.email
      max_retries     = 0
      timeout         = "180s"

      containers {
        image   = "me-central1-docker.pkg.dev/triage-502706/ist-triage-repo/ist-triage-soc2:batch2-20260804"
        command = ["node"]
        args    = ["scripts/dastProbe.mjs", "https://triagedsoc2.irisstar.tech"]
      }
    }
  }

  lifecycle {
    ignore_changes = [client, client_version]
  }
}

resource "google_cloud_run_v2_job_iam_member" "dast_probe_invoker" {
  name     = google_cloud_run_v2_job.dast_probe.name
  location = "me-central1"
  role     = "roles/run.invoker"
  member   = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}

resource "google_cloud_scheduler_job" "dast_probe_trigger" {
  name        = "dast-probe-soc2-trigger"
  region      = "me-central1"
  schedule    = "0 6 * * 1"
  time_zone   = "Etc/UTC"
  description = "Weekly lightweight DAST-style probe against soc2 (NFR-002/AI-002). Job failure (non-zero exit) is the alert signal for any high/critical finding."

  retry_config {
    retry_count = 0
  }

  http_target {
    uri         = "https://me-central1-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/triage-502706/jobs/${google_cloud_run_v2_job.dast_probe.name}:run"
    http_method = "POST"
    oauth_token {
      service_account_email = "1096520215793-compute@developer.gserviceaccount.com"
    }
  }
}

resource "google_cloud_run_v2_job" "generate_monthly_sli_report" {
  name     = "generate-monthly-sli-report-soc2"
  location = "me-central1"

  template {
    template {
      service_account = data.google_service_account.cloudrun_runtime.email
      max_retries     = 0
      timeout         = "180s"

      containers {
        # Superseded 2026-08-05 (NFR-123/NFR-189 real closure batch):
        # replaces the earlier scripts/generateMonthlySliReport.mjs (which
        # only queried latency/saturation and deliberately never computed
        # an availability/error-rate percentage or SLO pass/fail verdict)
        # with the real TS service (src/services/sliReportService.ts) -
        # all 4 SLIs, SLO comparison, audit trail, idempotency.
        image   = "me-central1-docker.pkg.dev/triage-502706/ist-triage-repo/ist-triage-soc2:sli-report-20260805"
        command = ["node"]
        args    = ["dist/scripts/generateMonthlySliReport.js"]

        env {
          name  = "GCP_PROJECT_ID"
          value = "triage-502706"
        }
        env {
          name  = "SLI_REPORT_ENVIRONMENT_LABEL"
          value = "soc2-staging"
        }
        env {
          name  = "SLI_REPORT_SERVICE_NAME"
          value = "ist-triage-soc2"
        }
        env {
          name  = "SLI_REPORT_UPTIME_CHECK_ID"
          value = "ist-triage-soc2-uptime-0ezfab_LZ7I"
        }
        env {
          name  = "SLI_REPORT_CLOUDSQL_DATABASE_ID"
          value = "triage-502706:ist-triage-postgres-uat"
        }
        env {
          name  = "SLI_REPORT_CLOUDSQL_MAX_CONNECTIONS"
          value = "25"
        }
        # SLI_REPORT_RECIPIENT_EMAIL is deliberately NOT set here - no
        # customer email address is hardcoded into infrastructure config.
        # Until a real Qatar Airways recipient and MS_GRAPH_* live-mode
        # secrets are configured, this job safely generates and audits the
        # report without emailing it (the same dry-run-by-default posture
        # every other integration in this app already follows).
        env {
          name = "DATABASE_URL"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.soc2_database_url.secret_id
              version = "latest"
            }
          }
        }

        volume_mounts {
          name       = "cloudsql"
          mount_path = "/cloudsql"
        }
      }

      volumes {
        name = "cloudsql"
        cloud_sql_instance {
          instances = [data.google_sql_database_instance.shared.connection_name]
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [client, client_version]
  }
}

resource "google_cloud_run_v2_job_iam_member" "generate_monthly_sli_report_invoker" {
  name     = google_cloud_run_v2_job.generate_monthly_sli_report.name
  location = "me-central1"
  role     = "roles/run.invoker"
  member   = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}

resource "google_cloud_scheduler_job" "monthly_sli_report_trigger" {
  name        = "monthly-sli-report-soc2-trigger"
  region      = "me-central1"
  schedule    = "0 7 1 * *"
  time_zone   = "Etc/UTC"
  description = "Monthly SLI/SLO report generation (NFR-189). Produces report content in Cloud Logging; delivery to QR is a separate, not-yet-automated process step."

  retry_config {
    retry_count = 0
  }

  http_target {
    uri         = "https://me-central1-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/triage-502706/jobs/${google_cloud_run_v2_job.generate_monthly_sli_report.name}:run"
    http_method = "POST"
    oauth_token {
      service_account_email = "1096520215793-compute@developer.gserviceaccount.com"
    }
  }
}

# --- Synthetic business-flow check (NFR-124) ---
# Real dedicated secrets for the synthetic-monitoring identity's password
# and MFA TOTP secret - never a real human persona's credentials. Values
# are populated manually after the job's identity is enrolled live
# (docs/operations/nfr-quick-wins-2026-08-07.md documents the exact steps),
# same "secret created, value set out-of-band" pattern already used for
# the other soc2 secrets.
resource "google_secret_manager_secret" "synthetic_monitor_password" {
  secret_id = "ist-triage-soc2-synthetic-monitor-password"

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret" "synthetic_monitor_mfa_secret" {
  secret_id = "ist-triage-soc2-synthetic-monitor-mfa-secret"

  replication {
    auto {}
  }
}

resource "google_cloud_run_v2_job" "synthetic_business_flow_check" {
  name     = "synthetic-business-flow-check-soc2"
  location = "me-central1"

  template {
    template {
      service_account = data.google_service_account.cloudrun_runtime.email
      max_retries     = 0
      timeout         = "60s"

      containers {
        image   = "me-central1-docker.pkg.dev/triage-502706/ist-triage-repo/ist-triage-soc2:synthetic-flow-fix-20260807"
        command = ["node"]
        # Targets the Cloud Run service's own origin URL, not the
        # triagedsoc2.irisstar.tech custom domain - confirmed via direct
        # testing that Firebase Hosting's cookie-forwarding limitation
        # (already documented elsewhere this engagement) breaks the
        # cookie-based session this check relies on when going through
        # the custom domain, even though the underlying app and session
        # logic work correctly.
        args = ["dist/scripts/syntheticBusinessFlowCheck.js", "https://ist-triage-soc2-gv6v4zyvuq-ww.a.run.app"]

        env {
          name = "SYNTHETIC_MONITOR_PASSWORD"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.synthetic_monitor_password.secret_id
              version = "latest"
            }
          }
        }
        env {
          name = "SYNTHETIC_MONITOR_MFA_SECRET"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.synthetic_monitor_mfa_secret.secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [client, client_version]
  }
}

resource "google_cloud_run_v2_job_iam_member" "synthetic_business_flow_check_invoker" {
  name     = google_cloud_run_v2_job.synthetic_business_flow_check.name
  location = "me-central1"
  role     = "roles/run.invoker"
  member   = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}

resource "google_cloud_scheduler_job" "synthetic_business_flow_check_trigger" {
  name        = "synthetic-business-flow-check-soc2-trigger"
  region      = "me-central1"
  schedule    = "*/15 * * * *"
  time_zone   = "Etc/UTC"
  description = "Real business-flow synthetic transaction (login + MFA + authenticated queue read) against soc2 every 15 minutes (NFR-124). Job failure (non-zero exit) is the alert signal, same pattern as the DAST probe."

  retry_config {
    retry_count = 0
  }

  http_target {
    uri         = "https://me-central1-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/triage-502706/jobs/${google_cloud_run_v2_job.synthetic_business_flow_check.name}:run"
    http_method = "POST"
    oauth_token {
      service_account_email = "1096520215793-compute@developer.gserviceaccount.com"
    }
  }

  # The GCP API omits retry_config entirely when retry_count is the 0
  # default, so a `plan` always proposes re-adding this block even though
  # nothing changed. Provider-side noise, not real drift. See
  # docs/operations/infrastructure-drift-detection-runbook.md.
  lifecycle {
    ignore_changes = [retry_config]
  }
}

resource "google_secret_manager_secret_iam_member" "synthetic_monitor_password_accessor" {
  secret_id = google_secret_manager_secret.synthetic_monitor_password.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}

resource "google_secret_manager_secret_iam_member" "synthetic_monitor_mfa_secret_accessor" {
  secret_id = google_secret_manager_secret.synthetic_monitor_mfa_secret.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:1096520215793-compute@developer.gserviceaccount.com"
}
