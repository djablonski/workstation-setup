# Day-to-day entry points. `make` lists them.
# Ansible runs as root via sudo instead of `-K`: sudo here tries the
# fingerprint reader (pam_fprintd) before asking for a password, which Ansible's
# become prompt detection cannot handle. You authenticate once, by finger or
# password, and the play needs no further become password.
ANSIBLE := cd ansible && sudo ansible-playbook site.yml
CHEZMOI := chezmoi --source $(CURDIR)
CHEZMOI_CONFIG := $(HOME)/.config/chezmoi/chezmoi.toml
ISO_URL ?= https://download.fedoraproject.org/pub/fedora/linux/releases/45/Everything/x86_64/os/

.PHONY: help lint diff apply system home upgrade drift backup ks vm

help:
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

lint: ## Static checks (uses ansible-lint, ksvalidator, shellcheck if installed)
	cd ansible && ansible-playbook site.yml --syntax-check
	-command -v ansible-lint >/dev/null && cd ansible && ansible-lint site.yml
	-command -v ksvalidator  >/dev/null && ksvalidator kickstart/fedora-kde.ks
	-command -v shellcheck   >/dev/null && shellcheck kickstart/render.sh scripts/backup-home.sh home/dot_bashrc.d/*

diff: $(CHEZMOI_CONFIG) ## Preview system and home changes without applying
	$(ANSIBLE) --check --diff
	$(CHEZMOI) diff

apply: system home ## Converge system (Ansible) and home (chezmoi)

system: ## Converge the system with Ansible
	$(ANSIBLE) --diff

# First run: create the chezmoi config (asks for name/email once).
$(CHEZMOI_CONFIG):
	$(CHEZMOI) init

home: $(CHEZMOI_CONFIG) ## Apply dotfiles, Brewfile, Node and KDE settings with chezmoi
	$(CHEZMOI) apply -v

upgrade: ## Upgrade everything: dnf, flatpak, brew
	sudo dnf upgrade --refresh
	flatpak update
	brew update && brew upgrade

drift: ## Show what is installed or changed but not declared
	@echo "== brew formulae not in the Brewfile (brew bundle cleanup --global --force removes them)"
	-brew bundle cleanup --global
	@echo "== files in ~ that differ from chezmoi's source"
	-$(CHEZMOI) status
	@echo "== recent dnf transactions (look for Reason = User with dnf history info <id>)"
	dnf history list | head -15

backup: ## Snapshot ~ to DEST=<dir> as a tarball (COMPRESS=gz|bz2); DRY=1 totals, LIST=1 per-folder sizes (DEPTH=n), EXCLUDE="~/a ~/b"
	@test -n "$(DEST)$(DRY)$(LIST)" || { echo 'usage: make backup DEST=<dir> [COMPRESS=gz|bz2] [DRY=1 | LIST=1 [DEPTH=n]] [EXCLUDE="~/dir ..."]'; exit 1; }
	scripts/backup-home.sh $(if $(filter gz,$(COMPRESS)),-z)$(if $(filter bz2,$(COMPRESS)),-b) $(if $(LIST),-l $(if $(DEPTH),-d $(DEPTH)),$(if $(DRY),-n)) $(foreach x,$(EXCLUDE),-x $(x)) $(DEST)

ks: ## Render the kickstart with password hash and repo URL
	kickstart/render.sh

vm: ks ## Test the full install in a throwaway libvirt VM (wipes the VM disk only)
	virt-install --name workstation-setup-test --memory 6144 --vcpus 4 \
	  --disk size=40 --os-variant fedora-unknown --boot uefi \
	  --location $(ISO_URL) \
	  --initrd-inject kickstart/build/fedora-kde.cfg \
	  --extra-args "inst.ks=file:/fedora-kde.cfg ks.layout=vm"
