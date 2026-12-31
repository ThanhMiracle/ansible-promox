SHELL := /bin/bash
INVENTORY ?= inventories/lab/hosts.ini
ANSIBLE_ARGS ?= --ask-vault-pass
RUN = ansible-playbook -i $(INVENTORY)
.DEFAULT_GOAL := help
.PHONY: help deps inventory ping check preflight common harbor kubernetes storage argocd jenkins postgresql redis orderly verify install
help:
	@echo 'make orderly     Opt in to Orderly database and Redis access after installation'
	@echo 'make deps        Install Ansible Galaxy collection (activate your venv first)'
	@echo 'make inventory   Print inventory tree'
	@echo 'make ping        Test SSH connectivity'
	@echo 'make check       Ansible syntax check'
	@echo 'make install     Install all inventory VMs in dependency order'
	@echo 'Available stages are preflight common harbor kubernetes storage argocd jenkins postgresql redis verify'
deps:
	ansible-galaxy collection install -r requirements.yml
inventory:
	ansible-inventory -i $(INVENTORY) --graph $(ANSIBLE_ARGS)
ping:
	ansible all -i $(INVENTORY) -m ping $(ANSIBLE_ARGS)
check:
	$(RUN) site.yml --syntax-check $(ANSIBLE_ARGS)
preflight:
	$(RUN) playbooks/00-preflight.yml $(ANSIBLE_ARGS)
common:
	$(RUN) playbooks/10-common.yml $(ANSIBLE_ARGS)
harbor:
	$(RUN) playbooks/20-harbor.yml $(ANSIBLE_ARGS)
kubernetes:
	$(RUN) playbooks/30-kubernetes.yml $(ANSIBLE_ARGS)
storage:
	$(RUN) playbooks/40-storage.yml $(ANSIBLE_ARGS)
argocd:
	$(RUN) playbooks/50-argocd.yml $(ANSIBLE_ARGS)
jenkins:
	$(RUN) playbooks/60-jenkins.yml $(ANSIBLE_ARGS)
postgresql:
	$(RUN) playbooks/70-postgresql.yml $(ANSIBLE_ARGS)
redis:
	$(RUN) playbooks/80-redis.yml $(ANSIBLE_ARGS)
orderly:
	$(RUN) playbooks/85-orderly.yml $(ANSIBLE_ARGS)
verify:
	$(RUN) playbooks/90-verify.yml $(ANSIBLE_ARGS)
install:
	$(RUN) site.yml $(ANSIBLE_ARGS)
