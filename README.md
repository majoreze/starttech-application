# MuchToDo – Cloud-Native Application

A full-stack task-management application deployed on AWS. The frontend uses React, TypeScript and Vite; the backend is a Go API. The frontend is delivered through Amazon S3 and CloudFront, while the backend is containerised, published to Amazon ECR and deployed to Amazon EKS.

> This README describes the implementation inspected in this repository. Items not yet implemented are identified in the final section rather than being presented as completed features.

## Contents

- [Architecture overview](#architecture-overview)
- [Technology stack](#technology-stack)
- [Repository structure](#repository-structure)
- [Prerequisites](#prerequisites)
- [Frontend](#frontend)
- [Backend](#backend)
- [Docker](#docker)
- [Kubernetes](#kubernetes)
- [CI/CD workflows](#cicd-workflows)
- [Security](#security)
- [Validation and troubleshooting](#validation-and-troubleshooting)
- [Known gaps and follow-up work](#known-gaps-and-follow-up-work)

## Architecture overview

The application is split into a frontend and backend.

**Frontend request flow:** Browser → CloudFront → private Amazon S3 origin (configured with Origin Access Control).

**API request flow:** Browser → CloudFront `/api/*` behaviour → Application Load Balancer (ALB) → Kubernetes Ingress/Service → backend Pod.

The React frontend is built into static assets and uploaded to S3 by GitHub Actions. CloudFront delivers those assets and routes API requests to the ALB. The Go API runs in EKS as a Kubernetes Deployment with two replicas. The backend is configured to use MongoDB for persistent data and Redis for caching.

The AWS infrastructure and Terraform modules are maintained in the separate `starttech-infra` repository. This repository contains application source, container configuration, Kubernetes manifests and GitHub Actions workflows.

## Technology stack

| Layer | Technology |
|---|---|
| Frontend | React 19, TypeScript, Vite 7 |
| UI and styling | Tailwind CSS, Radix UI, Lucide React |
| Backend | Go 1.25.1, Gin |
| Database | MongoDB |
| Cache | Redis |
| Containerisation | Docker, multi-stage Dockerfile |
| Image registry | Amazon ECR |
| Orchestration | Amazon EKS |
| Ingress/load balancing | AWS Load Balancer Controller, Application Load Balancer |
| Frontend hosting/CDN | Amazon S3, Amazon CloudFront |
| CI/CD | GitHub Actions |
| AWS workflow authentication | GitHub Actions OpenID Connect (OIDC) |

## Repository structure

```text
starttech-application/
├── .github/
│   └── workflows/
│       ├── backend-ci.yml
│       ├── frontend-ci-cd.yml
│       └── frontend-ci.yml
├── Client/
│   ├── public/
│   ├── src/
│   ├── package.json
│   └── package-lock.json
├── Server/
│   └── MuchToDo/
│       ├── cmd/
│       ├── internal/
│       ├── Dockerfile
│       ├── .dockerignore
│       ├── go.mod
│       └── go.sum
├── k8s/
│   ├── backend-deployer-rbac.yaml
│   ├── backend-deployment.yaml
│   ├── backend-ingress.yaml
│   └── backend-service.yaml
├── scripts/
│   ├── deploy-backend.sh
│   ├── deploy-frontend.sh
│   ├── health-check.sh
│   └── rollback.sh
└── evidence/
```

The `evidence/` directory contains assessment and verification material.

## Prerequisites

For local development, install:

- Git
- Node.js 22 and npm
- Go 1.25.1
- Docker
- `kubectl` for Kubernetes operations
- AWS CLI for AWS operations

Deployment also requires appropriate AWS access, a configured GitHub Actions self-hosted Linux x64 runner, an OIDC trust relationship for the deployment IAM role, and EKS/Kubernetes permissions.

## Frontend

The frontend is in `Client/`.

### Install dependencies

```bash
cd Client
npm ci
```

### Run locally

```bash
npm run dev
```

Vite displays the local development URL in the terminal.

### Lint and build

```bash
npm run lint
npm run build
```

The production build is written to `Client/dist/`.

Do not put credentials or private secrets in frontend configuration. Values compiled into a browser application are visible to users.

## Backend

The Go API is in `Server/MuchToDo/`.

### Download dependencies and run checks

```bash
cd Server/MuchToDo
go mod download
go mod verify
go test ./...
go vet ./...
```

The backend CI workflow also runs integration tests using the `integration` build tag:

```bash
INTEGRATION=true go test -tags=integration -timeout=10m ./...
```

Integration tests use Testcontainers and require a working container runtime.

### Build the API

```bash
go build -o muchtodo-api ./cmd/api
```

### Deployed configuration

The Kubernetes Deployment configures the backend with these environment variables:

| Variable | Purpose / handling |
|---|---|
| `PORT` | Listening port; set to `8080` in Kubernetes |
| `DB_NAME` | MongoDB database name; set to `much_todo_db` |
| `ENABLE_CACHE` | Enables cache integration |
| `REDIS_ADDR` | Redis endpoint and port |
| `COOKIE_DOMAINS` | Cookie domain configuration |
| `SECURE_COOKIE` | Secure-cookie setting |
| `ALLOWED_ORIGINS` | Allowed browser origin for CORS |
| `MONGO_URI` | MongoDB URI, read from Kubernetes Secret `backend-secret` |
| `JWT_SECRET_KEY` | JWT signing secret, read from Kubernetes Secret `backend-secret` |

The `backend-secret` Secret must exist in the `starttech` namespace and contain the keys `MONGO_URI` and `JWT_SECRET_KEY`. Do not commit actual secret values or print them in logs, screenshots or documentation.

## Docker

The backend Dockerfile is `Server/MuchToDo/Dockerfile`. It uses a multi-stage build:

- Build stage: `golang:1.25.1-alpine`.
- Runtime stage: `alpine:3.22`.
- The Go binary is compiled for Linux with CGO disabled and stripped build metadata.
- CA certificates are installed in the runtime image.
- The application runs as UID/GID `65534`, not root.
- The container exposes port `8080` and starts `./server`.

### Build locally

Run from the backend directory:

```bash
cd Server/MuchToDo
docker build -t muchtodo-backend:local .
```

### Run locally

Provide required settings through a local environment file that is excluded from source control. Never paste its contents into chat or logs.

```bash
docker run --rm \
  --name muchtodo-backend \
  -p 8080:8080 \
  --env-file .env \
  muchtodo-backend:local
```

The `.dockerignore` excludes Git metadata, environment files, logs, temporary files, local inspection artifacts and MongoDB key material from the Docker build context. Review it when adding files that should not enter the image.

## Deployment and operational scripts

The `scripts/` directory contains four shell scripts for deployment and operational tasks:

| Script | Purpose |
|---|---|
| `deploy-backend.sh` | Validates backend deployment prerequisites, builds or reuses the backend image, publishes it to ECR when required, updates the EKS Deployment and verifies rollout completion. |
| `deploy-frontend.sh` | Validates AWS deployment configuration, builds the frontend, synchronises assets to S3 and creates a CloudFront invalidation. |
| `health-check.sh` | Checks frontend and backend HTTP health endpoints and reports the results. |
| `rollback.sh` | Displays backend Deployment rollout history, requests confirmation and performs a Kubernetes rollback. |

The deployment scripts include confirmation checks before live deployment or rollback operations. Review their prerequisites and target resources before execution. In particular, frontend S3 synchronisation can delete destination objects absent from the local build output.

The presence of these scripts does not by itself prove that every execution path has been tested.

## Kubernetes

The manifests are in `k8s/` and use the `starttech` namespace.

| Manifest | Resource | Purpose |
|---|---|---|
| `backend-deployment.yaml` | Deployment `backend-api` | Runs two backend replicas |
| `backend-service.yaml` | Service `backend-service` | Stable in-cluster access |
| `backend-ingress.yaml` | Ingress `backend-ingress` | ALB ingress through AWS Load Balancer Controller |
| `backend-deployer-rbac.yaml` | Role and RoleBinding | Restricts selected operations on the backend Deployment |

### Deployment characteristics

- Two replicas.
- Rolling update with `maxSurge: 1` and `maxUnavailable: 0`.
- Container port `8080`.
- Startup and liveness probes use `/ping`.
- Readiness probe uses `/api/health`.
- CPU and memory requests and limits are defined.
- MongoDB URI and JWT signing key are referenced from `backend-secret`.

The Service is `ClusterIP`, exposes port `80`, and forwards traffic to the container's named HTTP port (`8080`).

The Ingress uses the `alb` ingress class, internet-facing scheme, IP target mode and `/api/health` as its ALB health-check path. Its subnet annotation and AWS-specific settings must remain consistent with the infrastructure deployment.

### Validate manifests

Run from the repository root:

```bash
kubectl apply --dry-run=client -f k8s/backend-deployment.yaml
kubectl apply --dry-run=client -f k8s/backend-service.yaml
kubectl apply --dry-run=client -f k8s/backend-ingress.yaml
kubectl apply --dry-run=client -f k8s/backend-deployer-rbac.yaml
```

These are client-side dry runs; they do not deploy changes. They do not replace validation against the live cluster.

### Inspect the workload

```bash
kubectl get deployments,pods,services,ingress -n starttech
kubectl rollout status deployment/backend-api -n starttech
kubectl describe deployment backend-api -n starttech
kubectl logs deployment/backend-api -n starttech
```

### RBAC note

The `backend-deployer` Role permits `get`, `patch` and `watch` on the `backend-api` Deployment in the `starttech` namespace. Its RoleBinding grants that Role to the Kubernetes group `starttech-deployers`.

The RoleBinding does not itself map an AWS IAM identity into that Kubernetes group. EKS access configuration must provide the corresponding identity/group mapping. Verify that mapping and test effective permissions before relying on this RBAC policy as an enforced deployment boundary.

## CI/CD workflows

Workflows are stored in `.github/workflows/`.

### Frontend: `frontend-ci-cd.yml`

The current frontend workflow targets `runner-validation`. It runs for relevant changes under `Client/` or changes to the workflow, and supports manual dispatch.

**CI job:**

1. Checks out the repository.
2. Sets up Node.js 22.
3. Installs dependencies using `npm ci`.
4. Runs `npm audit`.
5. Runs ESLint.
6. Builds the frontend.
7. Uploads `Client/dist/` as the `frontend-dist` artifact.

**CD job:**

- Runs after successful frontend CI.
- Deploys only on a push to `runner-validation`.
- Uses a self-hosted Linux x64 runner.
- Uses GitHub OIDC to assume the configured AWS IAM role.
- Syncs the build artifact to the frontend S3 bucket.
- Creates a CloudFront invalidation and waits for completion.

Pull requests and manual workflow dispatches do not deploy under the current job condition.

### Backend: `backend-ci.yml`

The backend workflow targets `runner-validation`, runs for relevant backend changes and supports manual dispatch.

Its jobs are:

1. **Unit tests:** downloads and verifies Go dependencies, runs `go test ./...` and `go vet ./...`.
2. **Integration tests:** runs integration-tagged tests.
3. **Build:** compiles the API and builds the Docker image.
4. **Publish and deploy:** on a push to `runner-validation`, uses a self-hosted runner and GitHub OIDC to authenticate to AWS and log in to ECR. It builds the image if the commit-SHA tag does not already exist, or retrieves the existing image. Trivy then scans the image for HIGH and CRITICAL OS and application-library vulnerabilities. The workflow uploads a JSON vulnerability report when one is available. If the scan passes, a newly built image is published to ECR; the workflow then updates the EKS Deployment image using `kubectl set image`, waits for rollout completion and verifies the deployed image.

The deployment job depends on successful completion of the unit-test, integration-test and build jobs.

### Older frontend workflow: `frontend-ci.yml`

This is a separate validation-only workflow targeting `feature/full-stack`. It installs dependencies, runs `npm audit`, lint and build. It does not deploy the frontend. Confirm whether this branch/workflow is still required before removing or consolidating it.

### OIDC and runner requirements

Deployment requires:

- A configured self-hosted Linux x64 runner with required tools and network access.
- A GitHub OIDC trust relationship for the IAM role.
- IAM permissions scoped to the AWS operations and resources used by the workflow.
- EKS authentication and Kubernetes authorisation for the deployment identity.

Do not store long-lived AWS access keys in the workflow. Keep IAM permissions least-privileged and review them when workflow steps change.

## Security

Controls visible in the inspected repository and deployment configuration include:

- Git ignore rules for environment files and local sensitive artifacts.
- Docker ignore rules to keep environment files and key material out of the build context.
- A multi-stage backend image with a non-root runtime user.
- Kubernetes Secrets for the MongoDB URI and JWT signing key.
- Kubernetes resource requests and limits.
- A Kubernetes Role/RoleBinding scoped to a named Deployment and namespace.
- GitHub Actions OIDC authentication for AWS deployment rather than static AWS credentials in workflow configuration.
- Frontend dependency auditing with `npm audit`.
- Trivy image vulnerability scanning configured in the backend deployment workflow for HIGH and CRITICAL OS and application-library vulnerabilities.

The Trivy scan is configured as a deployment gate. Its successful execution and report generation still require verification through an actual workflow run.

Repeat security checks when dependencies, images, IAM permissions, Kubernetes manifests or workflow steps change.

## Validation and troubleshooting

### Frontend build fails

```bash
cd Client
npm ci
npm run lint
npm run build
```

Check the Node.js version and inspect the first TypeScript, ESLint or Vite error.

### Backend tests fail

```bash
cd Server/MuchToDo
go mod download
go mod verify
go test ./...
go vet ./...
```

For integration tests, confirm Docker is running and inspect Testcontainers output.

### Pod is not ready

```bash
kubectl get pods -n starttech
kubectl describe pod <pod-name> -n starttech
kubectl logs <pod-name> -n starttech
kubectl get secret backend-secret -n starttech
```

Do not print Secret values. Confirm that the Secret exists and has the expected keys without exposing its contents.

### Deployment rollout does not complete

```bash
kubectl rollout status deployment/backend-api -n starttech
kubectl describe deployment backend-api -n starttech
kubectl get events -n starttech --sort-by=.lastTimestamp
```

Check image pull errors, readiness probe failures, missing Secret references, resource constraints and application logs.

### Frontend changes are not visible

Check that the frontend workflow completed, the S3 sync succeeded and the CloudFront invalidation completed. Also inspect browser caching and deployed build assets.

## Known gaps and follow-up work

The following differences were identified during repository inspection against the assessment's requested structure. They are not represented as completed features:

1. **Trivy execution evidence:** Image vulnerability scanning is configured in the backend workflow, but a successful scan and resulting report artifact still need to be verified through an actual workflow run.
2. **Manifest image update:** The backend workflow updates the live Deployment using `kubectl set image`; it does not update and commit the image tag in the repository's Kubernetes manifest.
3. **Backend workflow filename:** The current file is `backend-ci.yml`; the assessment brief specifies `backend-ci-cd.yml`.
4. **Workflow consolidation:** Both `frontend-ci-cd.yml` and the older `frontend-ci.yml` exist. The older workflow targets a different branch and is validation-only.
5. **RBAC identity mapping:** The manifest defines the Kubernetes group `starttech-deployers`. Verify the EKS identity mapping and effective permissions for the deployment role.
6. **Infrastructure documentation:** Terraform provisioning and module details belong in the separate infrastructure repository's README.

Address these items through controlled changes and validate each change before deployment. Do not mark a gap complete until its implementation and evidence have been verified.

## Related repository

The AWS infrastructure is maintained separately in the `starttech-infra` repository, which contains Terraform configuration for the network, EKS cluster, storage, CDN and supporting AWS resources.
