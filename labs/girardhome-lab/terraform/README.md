# Girardhome lab Terraform deployment

This Terraform configuration provides a standalone deployment of the
`girardhome-lab` resources under `labs/girardhome-lab`.

To deploy individual APIs to an existing APIM gateway and Foundry account,
use the [API-only Terraform configurations](apis/README.md).

## Authenticate

```bash
az login
az account set --subscription "<subscription-id>"
```

For `EntraID` mode, set `tenant_id` and `allowed_group_id` in
`terraform.tfvars`. Create or reuse the approved security group before
deployment, and grant the APIM managed identity's service principal the
Microsoft Graph `GroupMember.Read.All` application permission with admin
consent.

Token rate limiting is enabled by default. Set
`token_rate_limit_enabled = false` to keep authentication, token metering, and
the identity swap while removing the 100,000 TPM per-caller APIM limit.

For `ApiKey` mode, set:

```hcl
auth_type = "ApiKey"
tenant_id = ""
allowed_group_id = ""
```

## Deploy

```bash
cd labs/girardhome-lab/terraform
terraform init
terraform plan
terraform apply
```

The outputs include the gateway URL, Foundry endpoint, account name, APIM
principal ID, FinOps workbook ID, discovery URL, and sensitive subscription key.
