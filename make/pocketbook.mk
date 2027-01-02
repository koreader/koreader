POCKETBOOK_DIR = $(PLATFORM_DIR)/pocketbook
PB_PACKAGE = koreader-$(DIST)$(KODEDUG_SUFFIX)-$(VERSION).zip

define UPDATE_PATH_EXCLUDES +=
tools
endef

update-prepare: all
	# ensure that the binaries were built for ARM
	file --dereference $(INSTALL_DIR)/koreader/luajit | grep ARM
	# Pocketbook launching scripts
	rm -rf $(INSTALL_DIR)/{applications,system}
	mkdir -p $(INSTALL_DIR)/applications
	mkdir -p $(INSTALL_DIR)/system/bin
	$(SYMLINK) $(POCKETBOOK_DIR)/koreader.app $(INSTALL_DIR)/applications/
	$(SYMLINK) $(POCKETBOOK_DIR)/system_koreader.app $(INSTALL_DIR)/system/bin/koreader.app
	$(SYMLINK) $(INSTALL_DIR)/koreader $(INSTALL_DIR)/applications/

# The release is built from `applications/koreader`, but installed to a
# hidden `applications/.koreader` directory: PocketBook's library would
# otherwise list our own files as books. Renaming when packaging (instead
# of in the staging directory) keeps hidden files excluded as usual.
update-zip: update-prepare
	$(strip $(call mkupdate,--manifest-transform=/^system\//d --rename=s:^applications/koreader/:applications/.koreader/: $(PB_PACKAGE),applications/koreader)) applications system

update: update-zip
