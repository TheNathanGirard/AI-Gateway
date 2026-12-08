@description('Name of the existing API Management service')
param apimName string

@description('Name of the existing Foundry account')
param foundryAccountName string

@description('Public API path exposed through API Management')
param apiPath string = 'foundry/decision'

@description('Authentication mode used by the Decision API')
@allowed([
  'EntraID'
  'ApiKey'
])
param authType string = 'EntraID'

@description('Tenant ID used to validate caller tokens in EntraID mode')
param tenantId string = ''

@description('Security group whose members may use the Decision API in EntraID mode')
param allowedGroupId string = ''

var backendName = '${foundryAccountName}-decision'
var entraPolicy = '''
<policies>
  <inbound>
    <base />
    <validate-azure-ad-token tenant-id="{tenant-id}" output-token-variable-name="jwt"
      failed-validation-httpcode="401" failed-validation-error-message="Unauthorized. A valid Entra token is required.">
      <audiences>
        <audience>https://cognitiveservices.azure.com</audience>
      </audiences>
    </validate-azure-ad-token>
    <set-variable name="oid" value="@(((Jwt)context.Variables[&quot;jwt&quot;]).Claims.GetValueOrDefault(&quot;oid&quot;, new string[]{&quot;&quot;})[0])" />
    <cache-lookup-value key="@(&quot;decision-grp-&quot; + (string)context.Variables[&quot;oid&quot;])" variable-name="inGroup" />
    <choose>
      <when condition="@(!context.Variables.ContainsKey(&quot;inGroup&quot;))">
        <authentication-managed-identity resource="https://graph.microsoft.com" output-token-variable-name="graphToken" />
        <send-request mode="new" response-variable-name="grp" timeout="10" ignore-error="false">
          <set-url>@($"https://graph.microsoft.com/v1.0/groups/{group-id}/transitiveMembers/microsoft.graph.user?$count=true&amp;$filter=id%20eq%20'{(string)context.Variables["oid"]}'&amp;$select=id")</set-url>
          <set-method>GET</set-method>
          <set-header name="Authorization" exists-action="override">
            <value>@("Bearer " + (string)context.Variables["graphToken"])</value>
          </set-header>
          <set-header name="ConsistencyLevel" exists-action="override">
            <value>eventual</value>
          </set-header>
        </send-request>
        <set-variable name="inGroup" value="@(((IResponse)context.Variables[&quot;grp&quot;]).Body.As&lt;JObject&gt;()[&quot;value&quot;].HasValues)" />
        <cache-store-value key="@(&quot;decision-grp-&quot; + (string)context.Variables[&quot;oid&quot;])" value="@((bool)context.Variables[&quot;inGroup&quot;])" duration="3600" />
      </when>
    </choose>
    <choose>
      <when condition="@(!(bool)context.Variables[&quot;inGroup&quot;])">
        <return-response>
          <set-status code="403" reason="Forbidden" />
          <set-header name="Content-Type" exists-action="override">
            <value>application/json</value>
          </set-header>
          <set-body>{"error":"Forbidden. You are not a member of an authorized group."}</set-body>
        </return-response>
      </when>
    </choose>
    <rate-limit-by-key calls="60" renewal-period="60" counter-key="@(&quot;decision-rpm-&quot; + (string)context.Variables[&quot;oid&quot;])" />
    <set-backend-service backend-id="{backend-id}" />
  </inbound>
  <backend>
    <base />
  </backend>
  <outbound>
    <base />
  </outbound>
  <on-error>
    <base />
    <choose>
      <when condition="@(context.Response != null &amp;&amp; context.Response.StatusCode == 401)">
        <set-header name="WWW-Authenticate" exists-action="override">
          <value>@($"Bearer error=\"invalid_token\", error_description=\"A valid Entra token is required\", resource_metadata=\"{context.Request.OriginalUrl.Scheme}://{context.Request.OriginalUrl.Host}/.well-known/oauth-protected-resource\"")</value>
        </set-header>
      </when>
    </choose>
  </on-error>
</policies>
'''
var apiKeyPolicy = '''
<policies>
  <inbound>
    <base />
    <rate-limit-by-key calls="60" renewal-period="60" counter-key="@(&quot;decision-rpm-&quot; + context.Subscription.Id)" />
    <set-backend-service backend-id="{backend-id}" />
  </inbound>
  <backend>
    <base />
  </backend>
  <outbound>
    <base />
  </outbound>
  <on-error>
    <base />
  </on-error>
</policies>
'''
var selectedPolicy = authType == 'EntraID' ? replace(replace(entraPolicy, '{tenant-id}', tenantId), '{group-id}', allowedGroupId) : apiKeyPolicy
var decisionPolicy = replace(selectedPolicy, '{backend-id}', backendName)

resource apim 'Microsoft.ApiManagement/service@2024-06-01-preview' existing = {
  name: apimName
}

resource foundry 'Microsoft.CognitiveServices/accounts@2025-06-01' existing = {
  name: foundryAccountName
}

resource backend 'Microsoft.ApiManagement/service/backends@2024-06-01-preview' = {
  name: backendName
  parent: apim
  properties: {
    description: 'Foundry Microsoft Decision API backend'
    url: '${foundry.properties.endpoint}providers/microsoft/v1/systemone'
    protocol: 'http'
    credentials: {
      #disable-next-line BCP037
      managedIdentity: {
        resource: 'https://cognitiveservices.azure.com'
      }
    }
  }
}

resource api 'Microsoft.ApiManagement/service/apis@2025-03-01-preview' = {
  name: 'decision-inference-api'
  parent: apim
  properties: {
    apiType: 'http'
    description: 'Microsoft Decision API'
    displayName: 'Decision API'
    format: 'openapi+json'
    path: apiPath
    protocols: [
      'https'
    ]
    subscriptionKeyParameterNames: {
      header: 'api-key'
      query: 'api-key'
      #disable-next-line BCP037
      bearer: authType == 'ApiKey' ? 'enabled' : 'disabled'
    }
    subscriptionRequired: authType == 'ApiKey'
    type: 'http'
    value: string(loadJsonContent('../../modules/apim/v3/specs/PassThrough.json'))
  }
}

resource policy 'Microsoft.ApiManagement/service/apis/policies@2024-06-01-preview' = {
  name: 'policy'
  parent: api
  properties: {
    format: 'rawxml'
    value: decisionPolicy
  }
  dependsOn: [
    backend
  ]
}
