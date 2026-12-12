# Retail Store on Amazon ECS

A five-service online shop running on AWS Fargate. All infrastructure is written in Terraform, and GitHub Actions builds and deploys it without any stored AWS keys.

The application code comes from the open-source [AWS Containers Retail Sample](https://github.com/aws-containers/retail-store-sample-app). The infrastructure in [`infra/`](./infra) and the pipelines in [`.github/workflows/`](./.github/workflows) were written for this repository.

![Home page of the shop](./docs/screenshots/home.png)

## Contents

- [Architecture](#architecture)
- [Services](#services)
- [Pipelines](#pipelines)
- [IAM roles](#iam-roles)
- [Deploy](#deploy)
- [Destroy](#destroy)
- [Design decisions](#design-decisions)
- [Problems solved](#problems-solved)
- [Screenshots](#screenshots)
- [Run locally](#run-locally)
- [License](#license)

## Architecture

```mermaid
flowchart TB
    user([Browser]) -->|HTTP 80| alb

    subgraph vpc["VPC 10.0.0.0/16, two Availability Zones"]
        subgraph public["Public subnets"]
            alb[Application Load Balancer]
            nat[NAT gateway]
        end
        subgraph private["Private subnets: ECS Fargate"]
            ui[ui]
            catalog[catalog]
            carts[carts]
            checkout[checkout]
            orders[orders]
        end
        subgraph database["Database subnets: no internet route"]
            mysql[(RDS MySQL)]
            redis[(ElastiCache Redis)]
            postgres[(RDS PostgreSQL)]
        end
    end

    dynamodb[(DynamoDB)]
    sqs[[SQS queue]]

    alb --> ui
    ui --> catalog & carts & checkout & orders
    checkout --> orders
    catalog --> mysql
    checkout --> redis
    orders --> postgres
    carts -->|through NAT| dynamodb
    orders -->|through NAT| sqs
```

Only the load balancer accepts traffic from the internet. The containers run in private subnets and have no public IP address. They use the NAT gateway for outgoing calls to ECR, CloudWatch, Secrets Manager, DynamoDB and SQS. The databases sit in subnets with no internet route, and their security groups accept connections only from the containers.

The services find each other by name (`http://catalog`, `http://orders`) through ECS Service Connect.

## Services

| Service | Language | Data store | Purpose |
| --- | --- | --- | --- |
| [ui](./src/ui) | Java | none | Web pages. The only service behind the load balancer |
| [catalog](./src/catalog) | Go | RDS MySQL | Products and categories |
| [carts](./src/cart) | Java | DynamoDB | Shopping carts |
| [checkout](./src/checkout) | Node.js | ElastiCache Redis | Checkout steps: address, delivery, payment |
| [orders](./src/orders) | Java | RDS PostgreSQL, SQS | Saves orders and publishes an event for each one |

## Pipelines

| Workflow | Starts | What it does |
| --- | --- | --- |
| [CI](./.github/workflows/ci.yml) | Every pull request and every push to `main` | Builds all five images without pushing them, then checks Terraform formatting and validity. Needs no AWS access |
| [Build and deploy](./.github/workflows/deploy.yml) | Push to `main` that changes `src/`, `infra/main/` or the workflow itself, or manually | Builds and pushes the five images, runs `terraform apply`, then tests the live pages |
| [Destroy](./.github/workflows/destroy.yml) | Manually, after typing `destroy` | Deletes everything in `infra/main` |

Steps of a deployment:

1. Five parallel jobs build one image each and push it to that service's ECR repository. The tag is the Git commit SHA.
2. `terraform apply` registers new task definitions that use this tag.
3. ECS performs a rolling update: it starts the new task, waits until it is healthy, then stops the old one. If the new task never becomes healthy, the deployment circuit breaker returns to the previous version and the pipeline fails.
4. A smoke test requests `/home`, `/catalog` and `/cart` through the load balancer. The run is green only if all three return HTTP 200.

## IAM roles

**GitHub Actions** logs in through OpenID Connect. GitHub issues a short-lived signed token, and AWS exchanges it for temporary credentials. Both roles trust only the `main` branch of this repository.

| Role | Used by | Allowed to |
| --- | --- | --- |
| `retail-gha-build` | Image build jobs | Push images to the five ECR repositories |
| `retail-gha-deploy` | Deploy and destroy jobs | Manage the AWS services used by this stack, in one region. For IAM, only roles named `retail-app-*` |

**Each ECS service** has two roles of its own, defined in [`infra/main/iam.tf`](./infra/main/iam.tf):

- The **execution role** is used by ECS to start the container: pull the image, read the database password and write logs.
- The **task role** is used by the application code while it runs.

| Service | Execution role | Task role |
| --- | --- | --- |
| ui | Own image, own logs | No permissions |
| catalog | Own image, own logs, MySQL password | No permissions |
| carts | Own image, own logs | Read and write items in the `retail-carts` table |
| checkout | Own image, own logs | No permissions |
| orders | Own image, own logs, PostgreSQL password | Send messages to the `retail-orders-events` queue |

## Deploy

Requirements: Terraform 1.10 or newer, the AWS CLI with an administrator login, and the GitHub CLI.

**1. Create the bootstrap resources.** This is done once, from a local machine. It creates the Terraform state bucket, the ECR repositories, the GitHub OIDC provider with its two roles, and an optional DNS zone.

```bash
cd infra/bootstrap
terraform init
terraform apply
```

In a fork, first set `github_repo` in [`variables.tf`](./infra/bootstrap/variables.tf) to your own repository, and `subdomain` to your own domain or an empty string.

**2. Give the account ID to the pipeline.**

```bash
gh variable set AWS_ACCOUNT_ID --body "$(terraform output -raw aws_account_id)"
```

**3. Deploy.** Push a change to `main`, or open **Actions > Build and deploy > Run workflow**. The address of the shop appears in the run summary.

**Optional: HTTPS on your own domain.** Set the repository variable `TF_EXTRA_ARGS` to `-var domain_name=<domain> -var hosted_zone_id=<zone id>`. The next deployment creates the certificate and the DNS record, and redirects HTTP to HTTPS.

## Destroy

Open **Actions > Destroy > Run workflow** and type `destroy`. This deletes the network, load balancer, containers, databases and all their data. The next deployment creates everything again with empty carts and orders and a new load balancer address.

The bootstrap resources stay, so the project can be deployed again. To remove them too, run `terraform destroy` in `infra/bootstrap`, but only after the Destroy workflow has finished, because the bootstrap contains the state bucket.

## Design decisions

| Decision | Reason |
| --- | --- |
| ECS Fargate instead of EKS | Five containers do not need a Kubernetes control plane. There are no servers to manage |
| Two Terraform stacks | The pipeline needs a state bucket and IAM roles before its first run, so `infra/bootstrap` creates them separately |
| OIDC instead of access keys | No long-lived AWS secret exists in GitHub, so none can leak |
| Commit SHA as an immutable image tag | Every running container can be traced to one commit, and a tag can never point to different code |
| Passwords generated by RDS | They are kept in Secrets Manager and never appear in the code, the Terraform state or GitHub |
| SQS instead of RabbitMQ | The orders service supports both. SQS has no broker to run and no password, because access is controlled by IAM |
| Plain resources, no Terraform modules | There is one environment, and every resource can be read directly in its file |

The stack is sized for a demonstration. It uses one NAT gateway, one task per service, single-AZ databases and no backups. A production setup would add a NAT gateway per zone, at least two tasks per service, Multi-AZ databases with backups, and HTTPS.

## Problems solved

**The catalog could not log in to MySQL (error 1045).** The generated password contained a `$`. The configuration library used by the service treated it as the start of an environment variable and removed it. Upgrading `go-envconfig` from 0.1.1 to 0.3.5 fixed it.

**GitHub could not assume the AWS roles.** GitHub now adds permanent numeric IDs to the repository name in its token, so the name alone did not match. The trust policy uses the new format, which also stops a re-created repository with the same name from using the roles.

**The pages returned HTTP 500 after a green deployment.** A task learns the Service Connect names when it starts, and the UI had started before the catalog. Terraform now starts the services in order: catalog, carts and orders, then checkout, then ui. The smoke test also checks real pages, because `/` returned 200 even when the catalog was down.

## Screenshots

### Shop

| Catalog | Product |
| --- | --- |
| ![Product catalog](./docs/screenshots/catalog.png) | ![Product page](./docs/screenshots/product.png) |

| Cart | Checkout |
| --- | --- |
| ![Shopping cart](./docs/screenshots/cart.png) | ![Checkout form](./docs/screenshots/checkout.png) |

A completed order, which passes through all five services:

![Order confirmation](./docs/screenshots/order.png)

### Pipeline

![Successful Build and deploy run](./docs/screenshots/pipeline.png)

### AWS

All five ECS services running:

![ECS services](./docs/screenshots/aws-ecs-services.png)

A rolling update in progress. `carts` briefly runs two tasks, the old one and the new one:

![ECS rolling update](./docs/screenshots/aws-ecs-rolling-update.png)

One ECR repository per service:

![ECR repositories](./docs/screenshots/aws-ecr.png)

RDS databases for the catalog and orders services:

![RDS databases](./docs/screenshots/aws-rds.png)

DynamoDB table for the carts service:

![DynamoDB table](./docs/screenshots/aws-dynamodb.png)

## Run locally

Docker is required. This starts the five services with local databases at http://localhost:8888:

```bash
DB_PASSWORD='<any password>' docker compose --project-directory src/app up --build --detach --wait
```

The first build takes several minutes. If `orders` is reported as unhealthy because RabbitMQ was still starting, run the same command again.

Stop them with `DB_PASSWORD=x docker compose --project-directory src/app down`.

## License

This project is licensed under the MIT-0 License.

This package depends on and may incorporate or retrieve a number of third-party
software packages (such as open source packages) at install-time or build-time
or run-time ("External Dependencies"). The External Dependencies are subject to
license terms that you must accept in order to use this package. If you do not
accept all of the applicable license terms, you should not use this package. We
recommend that you consult your company’s open source approval policy before
proceeding.

Provided below is a list of External Dependencies and the applicable license
identification as indicated by the documentation associated with the External
Dependencies as of Amazon's most recent review.

THIS INFORMATION IS PROVIDED FOR CONVENIENCE ONLY. AMAZON DOES NOT PROMISE THAT
THE LIST OR THE APPLICABLE TERMS AND CONDITIONS ARE COMPLETE, ACCURATE, OR
UP-TO-DATE, AND AMAZON WILL HAVE NO LIABILITY FOR ANY INACCURACIES. YOU SHOULD
CONSULT THE DOWNLOAD SITES FOR THE EXTERNAL DEPENDENCIES FOR THE MOST COMPLETE
AND UP-TO-DATE LICENSING INFORMATION.

YOUR USE OF THE EXTERNAL DEPENDENCIES IS AT YOUR SOLE RISK. IN NO EVENT WILL
AMAZON BE LIABLE FOR ANY DAMAGES, INCLUDING WITHOUT LIMITATION ANY DIRECT,
INDIRECT, CONSEQUENTIAL, SPECIAL, INCIDENTAL, OR PUNITIVE DAMAGES (INCLUDING
FOR ANY LOSS OF GOODWILL, BUSINESS INTERRUPTION, LOST PROFITS OR DATA, OR
COMPUTER FAILURE OR MALFUNCTION) ARISING FROM OR RELATING TO THE EXTERNAL
DEPENDENCIES, HOWEVER CAUSED AND REGARDLESS OF THE THEORY OF LIABILITY, EVEN
IF AMAZON HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH DAMAGES. THESE LIMITATIONS
AND DISCLAIMERS APPLY EXCEPT TO THE EXTENT PROHIBITED BY APPLICABLE LAW.

MariaDB Community License - [LICENSE](https://mariadb.com/kb/en/mariadb-licenses/)
MySQL Community Edition - [LICENSE](https://github.com/mysql/mysql-server/blob/8.0/LICENSE)
