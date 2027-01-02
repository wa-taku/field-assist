# 秘密の値は書かない。state_storage_account は環境変数（TF_VAR_state_storage_account）で渡す

# mainブランチのGitHub Actionsにだけ、デプロイを許す。
# 数字は、所有者とリポジトリに付いた変わらないID（gh api repos/（所有者）/（リポジトリ） で分かる）
github_subject = "repo:wa-taku@107201387/field-assist@1512706680:ref:refs/heads/main"

# Azure Pipelinesを使うときに入れる（docs/ci-cd.md）
# azure_devops = {
#   issuer  = "（発行者）"
#   subject = "（サブジェクト識別子）"
# }

# Geminiを使うGoogle Cloudのプロジェクト。消すと、次に動かしたときに許可も消える
google_project = "remote-assist-translator"

# 「AIに聞く」で使うAIと声を、Azureに置く。置くだけなら費用はかからない（docs/work-assistant.md）
azure_ai = true

# LiveKitを自社のVMで動かすときに true にする（docs/setup-livekit-vm.md）
# livekit_certificate = true
