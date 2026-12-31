# [ALPHNOLOGY] Installations created before the Octopus branding saved the old default names, and ConfigLoader
# never overwrites a saved setting. A name somebody chose stays.
class RenameSavedInstallationToOctopus < ActiveRecord::Migration[7.1]
  def up
    InstallationConfig.where(name: %w[INSTALLATION_NAME BRAND_NAME]).find_each do |config|
      config.update!(value: 'Octopus') if config.value == 'Chatwoot'
    end
    GlobalConfig.clear_cache
  end

  def down; end
end
