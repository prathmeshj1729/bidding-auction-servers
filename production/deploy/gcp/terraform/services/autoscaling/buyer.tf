# Copyright 2023 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

locals {
  gcp_project_id = "p3dx-depa-sandbox"
  environment    = "tst"
  image_repo     = "us-central1-docker.pkg.dev/p3dx-depa-sandbox/depa-buyer"
  buyer_operator = "iudx"
  default_region_config = {
    "us-central1" = {
      collector = {
        machine_type          = "e2-micro"
        min_replicas          = 1
        max_replicas          = 1
        zones                 = null
        max_rate_per_instance = null
      }
      backend = {
        machine_type          = "n2d-standard-4"
        min_replicas          = 1
        max_replicas          = 2
        zones                 = null
        max_rate_per_instance = null
      }
      frontend = {
        machine_type          = "n2d-standard-4"
        min_replicas          = 1
        max_replicas          = 2
        zones                 = null
        max_rate_per_instance = null
      }
    }
  }

  frontend_domain_ssl_certificate_id = ""
  frontend_certificate_map_id        = "//certificatemanager.googleapis.com/projects/p3dx-depa-sandbox/locations/global/certificateMaps/wildcard-buyer-iudx-org-in-cert-map"
  buyer_domain_name                  = "bfe.buyer.iudx.org.in"
  frontend_dns_zone                  = "bfe-buyer-iudx-org-in"

  buyer_traffic_splits = {
    "${local.environment}" = {
      image_tag             = "nonprod-4.10.0"
      traffic_weight        = 1000
      region_config         = local.default_region_config
      runtime_flag_override = {}
    }

    "${local.environment}-1" = {
      image_tag      = "nonprod-4.10.0"
      traffic_weight = 0
      region_config  = local.default_region_config
      runtime_flag_override = {}
    }
  }

  buyer_header_experiment = {
    "${local.environment}-h1" = {
      image_tag     = "nonprod-4.10.0"
      region_config = local.default_region_config
      runtime_flag_override = {}
      match_rules   = []
    }
  }

}

provider "google" {
  project = local.gcp_project_id
}

provider "google-beta" {
  project = local.gcp_project_id
}

resource "google_compute_project_metadata" "default" {
  project = local.gcp_project_id
  metadata = {
    enable-oslogin = "FALSE"
  }
}

# See README.md for instructions on how to use the secrets module.
module "secrets" {
  source = "../../../modules/secrets"
}

module "buyer" {
  for_each = merge(
    { for key, value in local.buyer_traffic_splits :
    key => value if value.traffic_weight > 0 },
    { for key, value in local.buyer_header_experiment :
    key => value if length(value.match_rules) > 0 }
  )

  source               = "../../../modules/buyer"
  environment          = each.key
  gcp_project_id       = local.gcp_project_id
  bidding_image        = "${local.image_repo}/bidding_service:${each.value.image_tag}"
  buyer_frontend_image = "${local.image_repo}/buyer_frontend_service:${each.value.image_tag}"
  # fakekv_service_port  = 1900 # Ignore this.

  runtime_flags = merge({
    # -- Ports & addresses (do not change) --------------------------------
    BIDDING_PORT                      = "50051"
    BUYER_FRONTEND_PORT               = "50051"
    BUYER_FRONTEND_HEALTHCHECK_PORT   = "50050"
    BIDDING_SERVER_ADDR               = "xds:///bidding"
    BFE_INGRESS_TLS                   = "1"
    BIDDING_EGRESS_TLS                = "0"
    AD_RETRIEVAL_KV_SERVER_EGRESS_TLS = "0"
    KV_SERVER_EGRESS_TLS              = "0"

    # -- Test mode ---------------------------------------------------------
    TEST_MODE = "true"

    # -- UDF fetch from GCS ------------------------------------------------
    BUYER_CODE_FETCH_CONFIG   = "{\"fetchMode\":0,\"biddingJsUrl\":\"https://storage.googleapis.com/p3dx-depa-sandbox-buyer-code/generateBid.js\",\"urlFetchPeriodMs\":13000000,\"urlFetchTimeoutMs\":30000,\"enableBuyerDebugUrlGeneration\":true,\"enablePrivateAggregateReporting\":false}"
    BIDDING_SIGNALS_FETCH_MODE = "NOT_FETCHED"
    UDF_NUM_WORKERS            = "4"
    ENABLE_PROTECTED_APP_SIGNALS = "false"
    ENABLE_PROTECTED_AUDIENCE    = "true"
    ROMA_TIMEOUT_MS              = "10000"
    JS_WORKER_QUEUE_LEN          = "200"
    PS_VERBOSITY                 = "10"
    GENERATE_BID_TIMEOUT_MS         = "60000"
    BIDDING_SIGNALS_LOAD_TIMEOUT_MS = "60000"
    PROTECTED_APP_SIGNALS_GENERATE_BID_TIMEOUT_MS = "60000"
    AD_RETRIEVAL_TIMEOUT_MS         = "60000"
    MAX_ALLOWED_SIZE_DEBUG_URL_BYTES   = "65536"
    MAX_ALLOWED_SIZE_ALL_DEBUG_URLS_KB = "3000"

    # -- TLS certs (from secrets module) -----------------------------------
    BFE_TLS_KEY  = module.secrets.tls_key
    BFE_TLS_CERT = module.secrets.tls_cert

    # -- Coordinator endpoints (production-ready, do not change) -----------
    PUBLIC_KEY_ENDPOINT                           = "https://publickeyservice.pa.gcp.privacysandboxservices.com/.well-known/protected-auction/v1/public-keys"
    PRIMARY_COORDINATOR_PRIVATE_KEY_ENDPOINT      = "https://privatekeyservice-a.pa-3.gcp.privacysandboxservices.com/v1alpha/encryptionKeys"
    SECONDARY_COORDINATOR_PRIVATE_KEY_ENDPOINT    = "https://privatekeyservice-b.pa-4.gcp.privacysandboxservices.com/v1alpha/encryptionKeys"
    PRIMARY_COORDINATOR_ACCOUNT_IDENTITY          = "a-opverifiedusr@ps-pa-coord-prd-g3p-wif.iam.gserviceaccount.com"
    SECONDARY_COORDINATOR_ACCOUNT_IDENTITY        = "b-opverifiedusr@ps-prod-pa-type2-fe82.iam.gserviceaccount.com"
    PRIMARY_COORDINATOR_REGION                    = "us-central1"
    SECONDARY_COORDINATOR_REGION                  = "us-central1"
    GCP_PRIMARY_WORKLOAD_IDENTITY_POOL_PROVIDER   = "projects/732552956908/locations/global/workloadIdentityPools/a-opwip/providers/a-opwip-pvdr"
    GCP_SECONDARY_WORKLOAD_IDENTITY_POOL_PROVIDER = "projects/99438709206/locations/global/workloadIdentityPools/b-opwip/providers/b-opwip-pvdr"
    GCP_PRIMARY_KEY_SERVICE_CLOUD_FUNCTION_URL    = "https://a-us-central1-encryption-key-service-cloudfunctio-j27wiaaz5q-uc.a.run.app"
    GCP_SECONDARY_KEY_SERVICE_CLOUD_FUNCTION_URL  = "https://b-us-central1-encryption-key-service-cloudfunctio-wdqaqbifva-uc.a.run.app"
    PRIVATE_KEY_CACHE_TTL_SECONDS                 = "3974400"
    KEY_REFRESH_FLOW_RUN_FREQUENCY_SECONDS        = "20000"

    # -- TCMalloc -----------------------------------------------------------
    BIDDING_TCMALLOC_BACKGROUND_RELEASE_RATE_BYTES_PER_SECOND = "4096"        # Example: 4096
    BIDDING_TCMALLOC_MAX_TOTAL_THREAD_CACHE_BYTES             = "10737418240" # Example: 10737418240
    BFE_TCMALLOC_BACKGROUND_RELEASE_RATE_BYTES_PER_SECOND     = "4096"
    BFE_TCMALLOC_MAX_TOTAL_THREAD_CACHE_BYTES                 = "10737418240"

    DEBUG_SAMPLE_RATE_MICRO = "0"
  }, each.value.runtime_flag_override)

  frontend_domain_name               = local.buyer_domain_name
  frontend_dns_zone                  = local.frontend_dns_zone
  operator                           = local.buyer_operator
  service_account_email              = "ba-services@p3dx-depa-sandbox.iam.gserviceaccount.com"
  vm_startup_delay_seconds           = 600   # Example: 200
  cpu_utilization_percent            = 0.6   # Example: 0.6
  use_confidential_space_debug_image = true  # true = allows SSH for debugging
  tee_impersonate_service_accounts   = ""    # empty because TEST_MODE = true
  collector_service_port             = 4317
  collector_startup_script = templatefile("../../../services/autoscaling/collector_startup.tftpl", {
    collector_port           = 4317
    otel_collector_image_uri = "otel/opentelemetry-collector-contrib:0.105.0"
    gcs_hmac_key             = module.secrets.gcs_hmac_key
    gcs_hmac_secret          = module.secrets.gcs_hmac_secret
    gcs_bucket               = "p3dx-depa-sandbox-buyer-code"
    gcs_bucket_prefix        = "consented-eventmessage-tst"
    file_prefix              = "iudx"
  })
  region_config                     = each.value.region_config
  enable_tee_container_log_redirect = true
}

module "buyer_frontend_load_balancing" {
  source               = "../../services/frontend_load_balancing"
  environment          = local.environment
  operator             = local.buyer_operator
  frontend_ip_address  = module.buyer[local.environment].frontend_address
  frontend_domain_name = local.buyer_domain_name
  frontend_dns_zone    = local.frontend_dns_zone

  frontend_domain_ssl_certificate_id = local.frontend_domain_ssl_certificate_id
  frontend_certificate_map_id        = local.frontend_certificate_map_id
  frontend_service_name              = "bfe"
  google_compute_backend_service_ids = {
    for buyer_key, buyer in module.buyer :
    buyer_key => buyer.google_compute_backend_service_id
  }
  traffic_weights        = { for key, value in local.buyer_traffic_splits : key => value.traffic_weight if value.traffic_weight > 0 }
  experiment_match_rules = { for key, value in local.buyer_header_experiment : key => value.match_rules if length(value.match_rules) > 0 }
}

module "buyer_dashboard" {
  source = "../../services/dashboards/buyer_dashboard"
  environment = join("|", concat(
    [for k, v in local.buyer_traffic_splits : k if v.traffic_weight > 0],
  [for k, v in local.buyer_header_experiment : k if length(v.match_rules) > 0]))
}

module "inference_dashboard" {
  source = "../../services/dashboards/inference_dashboard"
  environment = join("|", concat(
    [for k, v in local.buyer_traffic_splits : k if v.traffic_weight > 0],
  [for k, v in local.buyer_header_experiment : k if length(v.match_rules) > 0]))
}

module "k_anon_dashboard" {
  source = "../../services/dashboards/k_anon_dashboard"
  environment = join("|", concat(
    [for k, v in local.buyer_traffic_splits : k if v.traffic_weight > 0],
  [for k, v in local.buyer_header_experiment : k if length(v.match_rules) > 0]))
}

# use below to perform an in-place upgrade from pre 4.2 to 4.2 and after, replace $ENV with $local.environment value
# moved {
#   from = module.buyer
#   to   = module.buyer["$ENV"]
# }
# moved {
#   from = module.buyer["$ENV"].module.load_balancing.google_compute_url_map.default
#   to   = module.buyer_frontend_load_balancing.google_compute_url_map.default
# }
# moved {
#   from = module.buyer["$ENV"].module.load_balancing.google_compute_target_https_proxy.default
#   to   = module.buyer_frontend_load_balancing.google_compute_target_https_proxy.default
# }
# moved {
#   from = module.buyer["$ENV"].module.load_balancing.google_compute_global_forwarding_rule.xlb_https
#   to   = module.buyer_frontend_load_balancing.google_compute_global_forwarding_rule.xlb_https
# }
# moved {
#   from = module.buyer["$ENV"].module.load_balancing.google_dns_record_set.default
#   to   = module.buyer_frontend_load_balancing.google_dns_record_set.default
# }
# moved {
#   from = module.buyer["$ENV"].module.buyer_dashboard
#   to   = module.buyer_dashboard
# }
# moved {
#   from = module.buyer["$ENV"].module.inference_dashboard
#   to   = module.inference_dashboard
# }
