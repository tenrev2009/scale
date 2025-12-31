require 'sketchup.rb'
require 'extensions.rb'

module JMD
  module JackScale
    # PLUGIN_ID = File.basename(__FILE__, ".rb") # On peut garder ça si on veut, mais on ne l'utilise pas pour le chemin du dossier principal
    PLUGIN_SUBFOLDER_NAME = "jack_scale" # <<< DÉFINISSEZ LE NOM CORRECT DU SOUS-DOSSIER ICI
    PLUGIN_DIR = File.join(File.dirname(__FILE__), PLUGIN_SUBFOLDER_NAME)

    EXTENSION = SketchupExtension.new(
      "Jack Scale",
      File.join(PLUGIN_DIR, "jack_scale_main.rb") # Va maintenant chercher ".../Plugins/jack_scale/jack_scale_main.rb"
    )
    EXTENSION.description = "Redimensionne dynamiquement une partie d'un groupe ou composant sélectionné via un plan de section."
    EXTENSION.version     = "1.0.0"
    EXTENSION.creator     = "Votre Nom / Société"
    EXTENSION.copyright   = "#{Time.now.year}, Tous droits réservés"

    Sketchup.register_extension(EXTENSION, true) # Ligne 18

  end # module JackScale
end # module JMD