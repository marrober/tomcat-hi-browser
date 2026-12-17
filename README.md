# Hardened image viewer

## Run locally

Requires JDK 17 or newer and Maven.

```bash
mvn -B package
```

The WAR is `target/tomcat-hi-browser.war`. Deploy it as the root application on Tomcat 10 or 11, then open the server root.

Build and run it on the hardened image:

```bash
mvn -B package
podman build -t tomcat-hi-browser .
podman run --rm -p 8080:8080 tomcat-hi-browser
```

The image listens on port 8080 as uid 65532. The page reads `GET /api/vulnerabilities`. `POST /api/vulnerabilities` refreshes immediately; the background task refreshes on its own every hour.

| Variable | Default | Purpose |
| --- | --- | --- |
| `HIBROWSER_TAG_LIMIT` | `5` | Number of plain release tags to chart |
| `HIBROWSER_REFRESH_MINUTES` | `60` | How often to look for new tags |


## Required configuration


````bash
oc create secret generic github-access-token  -n tomcat-hi-browser --from-literal=token=
oc apply -f ~/data/<name>-api-access-secret.yml  -n tomcat-hi-browser
oc create secret generic -n tomcat-hi-browser argocd-env-secret --from-literal=ARGOCD_PASSWORD=$(oc get secret/openshift-gitops-cluster  -n openshift-gitops -o jsonpath='{.data.admin\.password}' | base64 -d) --from-literal=ARGOCD_USERNAME=admin
oc create secret generic acs-secret  -n tomcat-hi-browser \
  --from-literal=acs_api_token=<token> \
  --from-literal=acs_central_endpoint=$(oc get route/central -n stackrox -o jsonpath='{.spec.host}{":443"}')
````

Note that : ~/data/<name>-api-access-secret.yml is in the format:

````bash
apiVersion: v1
kind: Secret
metadata:
  name: quay-api-access-secret
data:
  .dockerconfigjson: <encoded>
````

Also create a secret with a plain username and password for the quay robot account to be used by cosign :

````bash
oc create secret -n tomcat-hi-browser generic quay-robot \
  --from-literal=username='<username>' \
  --from-literal=password='<password>'
  ````


and the <encoded> text is base 64 encoded robot account credentials.

A Secret called trustification-secret is required in the project. To create it use the command :

````bash
BOMBASTIC_API_URL="https://$(oc get route -n trusted-profile-analyzer -l app.kubernetes.io/component=server -o jsonpath='{.items[0].spec.host}')"
OIDC_ISSUER_URL=$(oc get cm server-auth -n trusted-profile-analyzer \
  -o jsonpath='{.data.auth\.yaml}' | awk '/clientId: cli/{f=1} f&&/issuerUrl:/{print $2; exit}')
OIDC_CLIENT_ID=cli
OIDC_CLIENT_SECRET=$(oc get secret oidc-cli -n trusted-profile-analyzer \
  -o jsonpath='{.data.client-secret}' | base64 -d)

echo $BOMBASTIC_API_URL
echo $OIDC_ISSUER_URL
echo $OIDC_CLIENT_ID
echo $OIDC_CLIENT_SECRET

oc create secret generic trustification-secret -n tomcat-hi-browser \
  --from-literal=bombastic_api_url="$BOMBASTIC_API_URL" \
  --from-literal=oidc_issuer_url="$OIDC_ISSUER_URL" \
  --from-literal=oidc_client_id="$OIDC_CLIENT_ID" \
  --from-literal=oidc_client_secret="$OIDC_CLIENT_SECRET"
  ````

### Create a long lived token

To create a token that will not time out quickly use the command below. This will create a token that will last 625 days.

````bash
oc create token pipeline --duration=15000h --bound-object-kind Secret --bound-object-name pipeline-dockercfg-<whatever>
````

Get the token and add it to the ACS registry integration as described below.

Get the default route : 

````bash
 oc get is/nodejs -o jsonpath='{"https://"}''{.status.publicDockerImageRepository}' | cut -d "/" -f 1-3
 ````

In ACS go to Platform configurations -> Integrations -> Image integration -> Generic Docker Registry and press the ‘Create integration’ button.
Fill in the details as :
	Integration name : OCP Registry
	Endpoint : https://default-route-openshift-image-registry.apps.cluster-.....
	Username : admin
	Password : token from above
	Check the option : Disable TLS certificate validation (insecure)
Test the integration and save if successful.

## ArgoCD Sync token

Generate an argocd sync token and add it to a secret :

````bash
ARGOCD_TOKEN=$(argocd proj role create-token pacman-delivery pacman-sync --grpc-web | grep Token | tr -d " " | awk -F':' '{print $2}')

oc create secret generic argocd-env-secret -n tomcat-hi-browser --from-literal=ARGOCD_AUTH_TOKEN="$ARGOCD_TOKEN"
````

## For signing container images

To enable tekton chains to sign container images and commit signatures and attestations to quay.io create a secret that provides the credentials for a quay.io robot account.

````bash
oc create secret generic quay-chains-creds --from-file=.dockerconfigjson=<(oc create secret docker-registry temp-quay-secret \
    --docker-server=quay.io \
    --docker-username='marrober+api_access' \
    --docker-password='<quay-robot-account-password>' \
    --dry-run=client -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d) --type=kubernetes.io/dockerconfigjson -n tomcat-hi-browser
````

Then patch the pipeline service account to reference the above secret

````bash
oc patch serviceaccount pipeline   -n tomcat-hi-browser   --type='json'   -p='[{"op": "add", "path": "/secrets/-", "value": {"name": "quay-chains-creds"}}]'
````
