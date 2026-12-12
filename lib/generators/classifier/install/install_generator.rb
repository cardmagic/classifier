require 'rails/generators'
require 'rails/generators/migration'

module Classifier
  module Generators
    class InstallGenerator < Rails::Generators::Base
      include Rails::Generators::Migration

      source_root File.expand_path('templates', __dir__)

      def self.next_migration_number(dirname)
        ActiveRecord::Migration.next_migration_number(current_migration_number(dirname) + 1)
      end

      def create_migration_file
        migration_template 'create_trained_classifiers.rb.tt', 'db/migrate/create_trained_classifiers.rb'
      end

      def create_model_file
        template 'trained_classifier.rb.tt', 'app/models/trained_classifier.rb'
      end

      def create_storage_file
        template 'classifier_storage.rb.tt', 'app/models/classifier_storage.rb'
      end

      def show_next_steps
        return unless behavior == :invoke

        readme 'NEXT_STEPS'
      end

      private

      def migration_version
        ActiveRecord::Migration.current_version
      end
    end
  end
end
