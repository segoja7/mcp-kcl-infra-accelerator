# Keycloak Stack

A reusable Keycloak deployment abstraction built with KRO and KCL. It provisions Keycloak and its database backend — either a local PostgreSQL instance or AWS RDS — from a single Kubernetes custom resource.

## Architecture

![Keycloak Stack Architecture](KRO-KEYCLOAK-1.drawio.png)

## Description

This example demonstrates how to use KCL to define a KRO **ResourceGraphDefinition** that generates a `KeycloakStack` CRD. Applying a `KeycloakStack` instance creates all the necessary Kubernetes resources for a fully functional Keycloak deployment.

The stack supports two deployment modes controlled by the `localTest` flag:

- **Local mode** (`localTest: true`) — Deploys an in-cluster PostgreSQL Deployment, Service, and Secret. Ideal for development and testing.
- **AWS RDS mode** (`localTest: false`) — Provisions an AWS RDS DBInstance with optional subnet group and security group, and connects Keycloak via an ExternalName Service. Supports three password management strategies.

## Project Structure

```
.
├── KRO-KEYCLOAK-1.drawio.png          # Architecture diagram
├── kcl_render/
│   └── KeycloakStack.yaml             # Rendered YAML output (KCL → Kubernetes manifest)
├── library/
│   ├── main.k                         # Core KCL logic and resource definitions
│   ├── kcl.mod                        # KCL module metadata
│   ├── blueprints/
│   │   └── Resourcegraphdefinition.k  # Simplified blueprint for ResourceGraphDefinition
│   ├── models/
│   │   └── kro_run/v1alpha1/
│   │       └── kro_run_v1alpha1_ResourceGraphDefinition.k  # Auto-generated CRD schema
│   └── policies/
│       └── ResourceGraphDefinitionPolicy.k  # Validation policy template
└── sample/
    ├── 01-local-dev.yaml              # Example: local development instance
    └── 02-aws-rds-deploy.yaml         # Example: AWS RDS production instance
```

## How It Works

`library/main.k` is the core of the project. It uses the `ResourcegraphdefinitionBlueprint` to define the `KeycloakStack` CRD schema and all its managed resources using KCL helper functions and CEL expressions.

### Helper Functions

| Function | Purpose |
|---|---|
| `_buildPostgresContainer` | Builds the PostgreSQL container spec with env vars from a Secret |
| `_buildServiceTemplate` | Builds a reusable ClusterIP Service template |
| `_includeWhenLocal` | Returns the CEL `includeWhen` condition based on `localTest` flag |
| `_tagsTemplate` | Generates standard `Name` and `Project` AWS tags |

### Resource Graph

The stack conditionally creates the following resources based on the deployment mode:

**Local mode** (`localTest: true`)

| Resource ID | Kind | Description |
|---|---|---|
| `postgresSecret` | Secret | Stores PostgreSQL credentials and connection info |
| `postgresDeployment` | Deployment | Runs a PostgreSQL container |
| `postgresService` | Service (ClusterIP) | Exposes PostgreSQL internally |

**AWS RDS mode** (`localTest: false`)

| Resource ID | Kind | Condition | Description |
|---|---|---|---|
| `rdsSubnetGroup` | DBSubnetGroup | No existing subnet group + subnets provided | Creates an RDS subnet group |
| `rdsSecurityGroup` | SecurityGroup (EC2) | No existing SGs + VPC ID provided | Creates a security group allowing port 5432 |
| `rdsPasswordSecret` | Secret | Direct password provided, no Secrets Manager | Stores the RDS password as a Kubernetes Secret |
| `rdsInstance` | DBInstance | `rdsManageMasterUserPassword: false` | Provisions the RDS instance with a manual password |
| `rdsInstanceManaged` | DBInstance | `rdsManageMasterUserPassword: true` | Provisions the RDS instance with AWS Secrets Manager |
| `awsSecretStore` | SecretStore (ESO) | `rdsManageMasterUserPassword: true` | Configures External Secrets Operator to access AWS Secrets Manager |
| `rdsPasswordSyncedSecret` | Secret | `rdsManageMasterUserPassword: true` | Placeholder Secret managed by ESO |
| `rdsPasswordExternalSecret` | ExternalSecret (ESO) | `rdsManageMasterUserPassword: true` | Syncs the RDS password from AWS Secrets Manager |
| `rdsSecret` | Secret | `rdsManageMasterUserPassword: false` | Connection Secret with endpoint, user, and password |
| `rdsSecretManaged` | Secret | `rdsManageMasterUserPassword: true` | Connection Secret with endpoint (password via ESO) |
| `rdsService` | Service (ExternalName) | `rdsManageMasterUserPassword: false` | Routes `postgres-service` to the RDS endpoint |
| `rdsServiceManaged` | Service (ExternalName) | `rdsManageMasterUserPassword: true` | Routes `postgres-service` to the managed RDS endpoint |

**Always created (both modes)**

| Resource ID | Kind | Description |
|---|---|---|
| `keycloakDeployment` | Deployment | Runs Keycloak with health probes and full env configuration |
| `keycloakService` | Service (ClusterIP) | Exposes Keycloak on port 8080 |

### RDS Password Strategies

The stack supports three mutually exclusive strategies for managing the RDS master password:

- **Option 1 — Direct password**: Set `rdsPassword`. A Kubernetes Secret (`rdsPasswordSecret`) is created automatically.
- **Option 2 — Existing Secret**: Set `rdsPasswordSecretName` (and optionally `rdsPasswordSecretKey`). The RDS instance references the existing Secret directly.
- **Option 3 — AWS Secrets Manager**: Set `rdsManageMasterUserPassword: true`. The RDS instance manages its own password in AWS Secrets Manager, and External Secrets Operator syncs it into the cluster.

## Prerequisites

- Kubernetes cluster with [kro](https://kro.run) installed
- [kubectl](https://kubernetes.io/docs/tasks/tools/)
- [KCL CLI](https://kcl-lang.io/docs/user_docs/getting-started/install) (to render KCL to YAML)
- For AWS RDS mode:
  - [AWS ACK RDS controller](https://aws-controllers-k8s.github.io/community/docs/community/overview/) for DBInstance and DBSubnetGroup
  - [AWS ACK EC2 controller](https://aws-controllers-k8s.github.io/community/docs/community/overview/) for SecurityGroup
  - [External Secrets Operator](https://external-secrets.io) (only when `rdsManageMasterUserPassword: true`)

## Setup

### 1. Render the KCL to YAML

From the `library/` directory, run:

```bash
kcl run main.k -o ../kcl_render/KeycloakStack.yaml
```

### 2. Apply the ResourceGraphDefinition

```bash
kubectl apply -f kcl_render/KeycloakStack.yaml
```

Verify it was registered:

```bash
kubectl get ResourceGraphDefinition
```

Expected output:

```
NAME             AGE
keycloak-stack   1m
```

### 3. Create a KeycloakStack instance

Review and customize one of the sample files, then apply it:

```bash
# Local development
kubectl apply -f sample/01-local-dev.yaml

# AWS RDS production
kubectl apply -f sample/02-aws-rds-deploy.yaml
```

### Check status

```bash
kubectl get keycloakstack <instance-name>
```

## Configuration

### Keycloak

| Parameter | Type | Default | Description |
|---|---|---|---|
| `projectName` | string | `demo` | Name used to label and identify all resources |
| `environment` | string | `dev` | Deployment environment (`dev` or `prod`) |
| `keycloakMode` | string | `start-dev` | Keycloak startup mode (`start-dev` or `start`) |
| `keycloakReplicas` | integer | `1` | Number of Keycloak replicas |
| `keycloakImage` | string | `quay.io/keycloak/keycloak:latest` | Keycloak container image |
| `keycloakAdminUser` | string | `admin` | Keycloak admin username |
| `keycloakHostname` | string | *required* | Hostname exposed via `KC_HOSTNAME` |
| `certificateSecretName` | string | — | TLS certificate Secret name (production) |
| `kcProxy` | string | `""` | Proxy mode: `forwarded`, `xforwarded`, or empty |
| `kcHttpEnabled` | boolean | `true` | Sets `KC_HTTP_ENABLED` (useful behind a proxy) |
| `resourceRequestsCpu` | string | `500m` | CPU request |
| `resourceRequestsMemory` | string | `1Gi` | Memory request |
| `resourceLimitsCpu` | string | `2000m` | CPU limit |
| `resourceLimitsMemory` | string | `2Gi` | Memory limit |

### Database mode

| Parameter | Type | Default | Description |
|---|---|---|---|
| `localTest` | boolean | *required* | `true` for local PostgreSQL, `false` for AWS RDS |
| `postgresImage` | string | `postgres:15` | PostgreSQL image (local mode only) |
| `postgresPassword` | string | *required* | PostgreSQL password (local mode) |

### AWS RDS (when `localTest: false`)

| Parameter | Type | Default | Description |
|---|---|---|---|
| `rdsInstanceClass` | string | `db.t3.micro` | RDS instance class |
| `rdsAllocatedStorage` | integer | `20` | Storage in GB |
| `rdsEngineVersion` | string | `15` | PostgreSQL engine version |
| `rdsDBName` | string | `keycloak` | Database name |
| `rdsUsername` | string | `keycloak` | Database master username |
| `rdsPassword` | string | — | Direct password (Option 1) |
| `rdsPasswordSecretName` | string | — | Existing Secret name (Option 2) |
| `rdsPasswordSecretKey` | string | `password` | Key in the existing Secret (Option 2) |
| `rdsManageMasterUserPassword` | boolean | `false` | Use AWS Secrets Manager (Option 3) |
| `rdsSubnetGroupName` | string | — | Existing subnet group name (skips creation) |
| `rdsSubnetIDs` | []string | — | Subnet IDs for the auto-created subnet group |
| `rdsVPCID` | string | — | VPC ID for the auto-created security group |
| `rdsSecurityGroupIDs` | []string | — | Existing security group IDs (skips creation) |
| `rdsAllowedCIDRs` | []string | — | CIDRs allowed to reach RDS on port 5432 |

## Usage Examples

### Local development

```yaml
apiVersion: kro.run/v1alpha1
kind: KeycloakStack
metadata:
  name: keycloak-local
  namespace: default
spec:
  projectName: "local-dev"
  keycloakHostname: "keycloak.local"
  postgresPassword: "dev-password-123"
  localTest: true
```

### AWS RDS with AWS Secrets Manager

```yaml
apiVersion: kro.run/v1alpha1
kind: KeycloakStack
metadata:
  name: keycloak-prod
  namespace: default
spec:
  projectName: "prod"
  keycloakHostname: "keycloak.example.com"
  postgresPassword: ""
  localTest: false
  rdsManageMasterUserPassword: true
  rdsSubnetIDs:
    - "subnet-xxxxxxxxxxxxxxxxx"
    - "subnet-yyyyyyyyyyyyyyyyy"
  rdsVPCID: "vpc-xxxxxxxxxxxxxxxxx"
  rdsAllowedCIDRs:
    - "10.0.0.0/8"
```

## Clean up

```bash
kubectl delete keycloakstack <instance-name>
kubectl delete -f kcl_render/KeycloakStack.yaml
```

## Notes

- All resource names are scoped by `projectName`, so multiple `KeycloakStack` instances can coexist in the same namespace.
- The `keycloakDeployment` always connects to `postgres-service` regardless of mode — in RDS mode this is an ExternalName Service pointing to the RDS endpoint.
- The `KEYCLOAK_ADMIN_PASSWORD` and `KC_DB_PASSWORD` env vars are resolved dynamically via CEL expressions that select the correct Secret based on the active password strategy.
- The `library/policies/ResourceGraphDefinitionPolicy.k` file provides a validation mixin template — uncomment the checks you want to enforce.
