#!/usr/bin/env bash
# Terraformのstate（作ったものの記録）の保存先を、日本に作る。最初に1回だけ動かす
#   az login を済ませてから: ./state.sh （名前。小文字と数字で3〜24文字。Azure全体で重複できない）
set -euo pipefail

account=${1:?保存先の名前を指定してください。例: ./state.sh examplestate}
group=${STATE_RESOURCE_GROUP:-remote-assist-state}
location=${LOCATION:-japaneast}

az provider register --namespace Microsoft.Storage --wait
az group create --name "$group" --location "$location" --output none

# キーでは開けず、権限を与えた人とCI/CDだけが読める。誤って壊したときは、前の版に戻せる
az storage account create --name "$account" --resource-group "$group" --location "$location" \
  --kind StorageV2 --sku Standard_LRS --min-tls-version TLS1_2 \
  --allow-blob-public-access false --allow-shared-key-access false --output none
az storage account blob-service-properties update --account-name "$account" --resource-group "$group" \
  --enable-versioning true --enable-delete-retention true --delete-retention-days 30 --output none
az storage container-rm create --storage-account "$account" --resource-group "$group" --name tfstate --output none

az role assignment create --role "Storage Blob Data Contributor" \
  --assignee-object-id "$(az ad signed-in-user show --query id --output tsv)" --assignee-principal-type User \
  --scope "$(az storage account show --name "$account" --resource-group "$group" --query id --output tsv)" --output none

echo "作りました。権限が行き渡るまで、数分かかることがあります。続けて次を実行してください:"
echo "  export STATE_STORAGE_ACCOUNT=$account"
