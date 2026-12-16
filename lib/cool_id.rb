# frozen_string_literal: true

require_relative "cool_id/version"
require "securerandom"
require "active_support/concern"

# The CoolId module provides functionality for generating and managing unique identifiers.
module CoolId
  # Error raised when CoolId is not configured for a model.
  class NotConfiguredError < StandardError; end

  # Error raised when the maximum number of retries is exceeded while generating a unique ID.
  class MaxRetriesExceededError < StandardError; end

  # Error raised when a prefix is already registered to another model.
  class DuplicatePrefixError < StandardError; end

  # Default separator used in generated IDs.
  DEFAULT_SEPARATOR = "_"

  # Default alphabet used for generating IDs.
  DEFAULT_ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyz"

  # Default length of the generated ID (excluding prefix and separator).
  DEFAULT_LENGTH = 12

  # Default maximum number of retries when generating a unique ID.
  DEFAULT_MAX_RETRIES = 1000

  # Default strategy for handling collisions when creating records.
  DEFAULT_STRATEGY = :probe

  # Available create strategies.
  # - :probe checks for an existing record before insert and draws again on a hit.
  # - :retry_probe is :probe, plus a retry when the unique index rejects the insert.
  # - :insert generates the id with no check, and retries when the unique index rejects the insert.
  # - :auto uses :insert if the database guarantees uniqueness on the id field, otherwise :retry_probe.
  STRATEGIES = %i[probe retry_probe insert auto].freeze

  # Struct representing a parsed CoolId.
  # @attr [String] key The unique part of the ID (excluding prefix and separator).
  # @attr [String] prefix The prefix of the ID.
  # @attr [String] id The full ID (prefix + separator + key).
  # @attr [Class] model_class The ActiveRecord model class associated with this ID.
  # @attr [Symbol] id_field The field in the model used to store the ID.
  Id = Struct.new(:key, :prefix, :id, :model_class, :id_field)

  class << self
    # @!attribute [rw] separator
    #   @return [String] The separator used in generated IDs.
    # @!attribute [rw] alphabet
    #   @return [String] The alphabet used for generating IDs.
    # @!attribute [rw] length
    #   @return [Integer] The length of the generated ID (excluding prefix and separator).
    # @!attribute [rw] max_retries
    #   @return [Integer] The maximum number of retries when generating a unique ID.
    # @!attribute [rw] id_field
    #   @return [Symbol, nil] The default field to use for storing the ID in models.
    attr_accessor :separator, :alphabet, :length, :max_retries, :id_field

    # @!attribute [rw] strategy
    #   @return [Symbol] The default create strategy, one of {STRATEGIES}.
    attr_reader :strategy

    # @param value [Symbol] One of {STRATEGIES}.
    # @raise [ArgumentError] If the strategy is unknown.
    def strategy=(value)
      @strategy = CoolId.validate_strategy(value)
    end

    # @param value [Symbol, nil] The strategy to validate.
    # @return [Symbol, nil] The validated strategy.
    # @raise [ArgumentError] If the strategy is unknown.
    def validate_strategy(value)
      return value if value.nil? || STRATEGIES.include?(value)
      raise ArgumentError, "Unknown strategy #{value.inspect}, expected one of #{STRATEGIES.map(&:inspect).join(", ")}"
    end

    # Configures the CoolId module.
    # @yield [self] Gives itself to the block.
    # @return [void]
    def configure
      yield self
    end

    # Resets the configuration to default values.
    # @return [void]
    def reset_configuration
      self.separator = DEFAULT_SEPARATOR
      self.alphabet = DEFAULT_ALPHABET
      self.length = DEFAULT_LENGTH
      self.max_retries = DEFAULT_MAX_RETRIES
      self.id_field = nil
      self.strategy = DEFAULT_STRATEGY
    end

    # @return [Registry] The default registry that keeps track of which prefixes are associated with which model classes.
    def registry
      @prefix_map ||= Registry.new
    end

    # Generates an ID based on the given configuration. Pure: it does not read the database.
    # @param config [Config] The configuration for ID generation.
    # @return [String] A new ID.
    def generate_id(config)
      alphabet = config.alphabet || @alphabet
      length = config.length || @length
      "#{config.prefix}#{separator}#{SecureRandom.alphanumeric(length, chars: alphabet.chars)}"
    end

    # Generates several IDs, e.g. for +insert_all+. Pure: it does not read the database.
    # @param config [Config] The configuration for ID generation.
    # @param count [Integer] The number of IDs to generate.
    # @return [Array<String>] The new IDs.
    def generate_ids(config, count)
      Array.new(count) { generate_id(config) }
    end

    # Generates an ID that does not exist in the model's table, drawing again on each hit.
    # @param config [Config] The configuration for ID generation.
    # @return [String] An ID that was unused when checked.
    # @raise [MaxRetriesExceededError] If every draw within the maximum number of retries was taken.
    def generate_probed_id(config)
      max_retries = config.max_retries || @max_retries
      id_field = resolve_cool_id_field(config.model_class)

      max_retries.times do
        full_id = generate_id(config)
        return full_id unless config.model_class.exists?(id_field => full_id)
      end
      raise MaxRetriesExceededError, "Failed to generate a unique ID after #{max_retries} attempts"
    end

    # A regex that finds ids in free text, built from each model's configuration: its prefix, the
    # separator, and the alphabet and length of the key. Matches are bounded by word boundaries, so
    # an id inside a longer token doesn't match part of it; pass +anchored: true+ (+\A...\z+) to
    # validate a single value instead. Longer prefixes are tried first, so a prefix that ends where
    # another begins (+db+ and +db_sch+) can't match as the shorter one.
    # @param models [Array<Class>] The models to match. Defaults to every registered model.
    # @param anchored [Boolean] Match the whole string rather than ids within text.
    # @return [Regexp]
    # @raise [NotConfiguredError] If a given model has no CoolId configuration.
    def pattern(*models, anchored: false)
      models = registry.models if models.empty?
      configs = models.map do |model|
        model.cool_id_config || raise(NotConfiguredError, "CoolId not configured for #{model}")
      end
      branches = configs.each_with_index.sort_by { |config, index| [-config.prefix.length, index] }
        .map { |config, _| pattern_source(config) }.uniq
      return /(?!)/ if branches.empty?

      body = (branches.size == 1) ? branches.first : "(?:#{branches.join("|")})"
      anchored ? /\A#{body}\z/ : /\b#{body}\b/
    end

    # Resolves the field (column) to use for storing the CoolId in a model.
    # @param model_class [Class] The ActiveRecord model class.
    # @return [Symbol] The field to use for storing the CoolId.
    def resolve_cool_id_field(model_class)
      model_class.cool_id_config&.id_field || CoolId.id_field || model_class.primary_key
    end

    private

    def pattern_source(config)
      length = config.length || @length
      "#{Regexp.escape(config.prefix)}#{Regexp.escape(separator)}[#{character_class(config.alphabet || @alphabet)}]{#{length}}"
    end

    # Escapes the characters for a character class, collapsing runs of three or more consecutive
    # characters into ranges, e.g. "0123456789" => "0-9".
    def character_class(alphabet)
      alphabet.chars.uniq.chunk_while { |a, b| b.ord == a.ord + 1 }.map do |run|
        (run.size >= 3) ? "#{Regexp.escape(run.first)}-#{Regexp.escape(run.last)}" : run.map { |char| Regexp.escape(char) }.join
      end.join
    end
  end

  self.separator = DEFAULT_SEPARATOR
  self.alphabet = DEFAULT_ALPHABET
  self.length = DEFAULT_LENGTH
  self.max_retries = DEFAULT_MAX_RETRIES
  self.strategy = DEFAULT_STRATEGY

  # Registry for managing prefixes and model classes.
  class Registry
    def initialize
      @prefix_map = {}
    end

    # Registers a prefix with a model class.
    # @param prefix [String] The prefix to register.
    # @param model_class [Class] The ActiveRecord model class to associate with the prefix.
    # @return [void]
    # @raise [DuplicatePrefixError] If the prefix is already registered to a different model.
    def register(prefix, model_class)
      existing = @prefix_map[prefix]
      if existing
        same_class = if existing.name && model_class.name
          existing.name == model_class.name
        else
          existing == model_class
        end
        unless same_class
          raise DuplicatePrefixError, "Prefix '#{prefix}' is already registered to #{existing.name}"
        end
      end
      @prefix_map[prefix] = model_class
    end

    # @return [Array<Class>] The registered model classes.
    def models
      @prefix_map.values.uniq
    end

    # Locates a record by its CoolId.
    # @param id [String] The CoolId to look up.
    # @return [ActiveRecord::Base, nil] The found record, or nil if not found.
    def locate(id)
      parsed = parse(id)
      return nil unless parsed

      id_field = CoolId.resolve_cool_id_field(parsed.model_class)
      parsed.model_class.find_by(id_field => id)
    end

    # Parses a CoolId into its components.
    # @param id [String] The CoolId to parse.
    # @return [Id, nil] The parsed Id object, or nil if parsing fails.
    def parse(id)
      components = id.split(CoolId.separator)
      prefix = components[0..-2].join(CoolId.separator)
      key = components[-1]
      model_class = @prefix_map[prefix]
      return nil unless model_class
      id_field = CoolId.resolve_cool_id_field(model_class)
      Id.new(key, prefix, id, model_class, id_field)
    end
  end

  # Configuration class for CoolId generation.
  class Config
    # @return [String] The prefix for generated IDs.
    attr_reader :prefix

    # @return [Integer, nil] The length of the generated ID (excluding prefix and separator).
    attr_reader :length

    # @return [String, nil] The alphabet to use for generating IDs.
    attr_reader :alphabet

    # @return [Integer, nil] The maximum number of retries when generating a unique ID.
    attr_reader :max_retries

    # @return [Class] The ActiveRecord model class associated with this configuration.
    attr_reader :model_class

    # @return [Symbol, nil] The field to use for storing the ID in the model.
    attr_reader :id_field

    # @return [Boolean] Whether STI subclasses inherit this configuration.
    attr_reader :inherit

    # @return [Symbol, nil] The create strategy for the model, or nil to use the global default.
    attr_reader :strategy

    # @return [Boolean] Whether +to_param+ returns the id field instead of the primary key.
    attr_reader :to_param

    # Initializes a new Config instance.
    # @param prefix [String, Symbol] The prefix for generated IDs.
    # @param model_class [Class] The ActiveRecord model class.
    # @param length [Integer, nil] The length of the generated ID (excluding prefix and separator).
    # @param alphabet [String, nil] The alphabet to use for generating IDs.
    # @param max_retries [Integer, nil] The maximum number of retries when generating a unique ID.
    # @param id_field [Symbol, nil] The field to use for storing the ID in the model.
    # @param inherit [Boolean] Whether STI subclasses inherit this configuration (default: false).
    # @param strategy [Symbol, nil] The create strategy, one of {STRATEGIES} (default: the global strategy).
    # @param to_param [Boolean] Whether +to_param+ returns the id field, when it isn't the primary key (default: false).
    def initialize(prefix:, model_class:, length: nil, alphabet: nil, max_retries: nil, id_field: nil, inherit: false, strategy: nil, to_param: false)
      @prefix = validate_prefix(prefix)
      @length = length
      @alphabet = validate_alphabet(alphabet)
      @max_retries = max_retries
      @model_class = model_class
      @id_field = id_field
      @inherit = inherit
      @strategy = CoolId.validate_strategy(strategy)
      @to_param = to_param
    end

    private

    # Validates the prefix, casting it to a string so symbols and strings are equivalent.
    # @param value [String, Symbol] The prefix to validate.
    # @return [String] The validated prefix.
    # @raise [ArgumentError] If the prefix is nil or empty.
    def validate_prefix(value)
      raise ArgumentError, "Prefix cannot be nil" if value.nil?
      value = value.to_s
      raise ArgumentError, "Prefix cannot be empty" if value.empty?
      value
    end

    # Validates the alphabet.
    # @param value [String, nil] The alphabet to validate.
    # @return [String, nil] The validated alphabet.
    # @raise [ArgumentError] If the alphabet includes the separator.
    def validate_alphabet(value)
      return nil if value.nil?
      raise ArgumentError, "Alphabet cannot include the separator '#{CoolId.separator}'" if value.include?(CoolId.separator)
      value
    end
  end

  # Module to be included in ActiveRecord models for CoolId functionality.
  module Model
    extend ActiveSupport::Concern

    class_methods do
      # @!attribute [rw] cool_id_setup_required
      #   @return [Boolean] Whether CoolId setup is required for this model.
      attr_writer :cool_id_config
      attr_accessor :cool_id_setup_required

      # Returns the CoolId config for this model.
      # For STI subclasses, inherits from the superclass when the parent config has inherit: true.
      # @return [Config, nil]
      def cool_id_config
        return @cool_id_config if @cool_id_config
        parent_config = superclass.respond_to?(:cool_id_config) ? superclass.cool_id_config : nil
        parent_config if parent_config&.inherit
      end

      # Configures CoolId for this model.
      # @param options [Hash] Options for configuring CoolId.
      # @option options [String, Symbol] :prefix The prefix for generated IDs.
      # @option options [Integer] :length The length of the generated ID (excluding prefix and separator).
      # @option options [String] :alphabet The alphabet to use for generating IDs.
      # @option options [Integer] :max_retries The maximum number of retries when generating a unique ID.
      # @option options [Symbol] :id_field The field to use for storing the ID in the model.
      # @option options [Symbol] :strategy The create strategy, one of {STRATEGIES}.
      # @option options [Boolean] :to_param Return the id field from +to_param+ when it isn't the primary key.
      # @return [void]
      def cool_id(options)
        @cool_id_config = Config.new(**options, model_class: self)
        @cool_id_resolved_strategy = nil
        CoolId.registry.register(@cool_id_config.prefix, self)
      end

      # Generates a new CoolId for this model.
      # @return [String] A new CoolId.
      def generate_cool_id
        CoolId.generate_id(cool_id_config)
      end

      # A regex matching this model's ids, built from its configuration. See {CoolId.pattern}.
      # @param anchored [Boolean] Match the whole string rather than ids within text.
      # @return [Regexp]
      def cool_id_pattern(anchored: false)
        CoolId.pattern(self, anchored: anchored)
      end

      # Generates new CoolIds for this model, e.g. for +insert_all+. Does not read the database.
      # @param count [Integer] The number of IDs to generate.
      # @return [Array<String>] New CoolIds.
      def generate_cool_ids(count)
        CoolId.generate_ids(cool_id_config, count)
      end

      # The create strategy in effect for this model. +:auto+ is resolved on first use and cached.
      # @return [Symbol] One of :probe, :retry_probe or :insert.
      def cool_id_strategy
        strategy = cool_id_config&.strategy || CoolId.strategy
        return strategy unless strategy == :auto

        @cool_id_resolved_strategy ||= resolve_auto_strategy
      end

      # Whether the database guarantees uniqueness of the id field: the primary key, or a unique, valid,
      # non-partial index (or non-deferrable unique constraint) on exactly the id field.
      # @return [Boolean]
      def cool_id_unique_guard?
        field = CoolId.resolve_cool_id_field(self).to_s
        return true if field == primary_key.to_s

        unique_id_field_indexes(field).any? || unique_id_field_constraints(field).any?
      end

      # Enforces CoolId setup for all descendants of this model.
      # @return [void]
      def enforce_cool_id_for_descendants
        @cool_id_setup_required = true
      end

      # Skips enforcing CoolId setup for this model.
      # @return [void]
      def skip_enforce_cool_id
        @cool_id_setup_required = false
      end

      # Inherits CoolId setup requirements to subclasses.
      # @param subclass [Class] The subclass inheriting from this model.
      # @return [void]
      def inherited(subclass)
        super
        if @cool_id_setup_required && !subclass.instance_variable_defined?(:@cool_id_setup_required)
          subclass.instance_variable_set(:@cool_id_setup_required, true)
        end
      end

      private

      def resolve_auto_strategy
        return :insert if cool_id_unique_guard?

        logger&.warn("CoolId: no unique index on #{table_name}.#{CoolId.resolve_cool_id_field(self)}, " \
          "falling back to :retry_probe for #{name}. Add a unique index to rely on the database.")
        :retry_probe
      end

      def cool_id_schema_cache
        pool = respond_to?(:connection_pool) ? connection_pool : nil
        pool.respond_to?(:schema_cache) ? pool.schema_cache : connection.schema_cache
      end

      def unique_id_field_indexes(field)
        cool_id_schema_cache.indexes(table_name).select do |index|
          index.unique && Array(index.columns).map(&:to_s) == [field] && index.where.blank? &&
            (!index.respond_to?(:valid?) || index.valid?)
        end
      end

      def unique_id_field_constraints(field)
        return [] unless connection.respond_to?(:unique_constraints)

        connection.unique_constraints(table_name).select do |constraint|
          Array(constraint.column).map(&:to_s) == [field] && constraint.deferrable.blank?
        end
      end
    end

    # Returns the id field when the model opts in with +to_param: true+ and stores its id outside the
    # primary key, so URLs don't expose the primary key. Otherwise Active Record's default.
    # @return [String, nil] +nil+ for an unsaved record.
    def to_param
      return super unless self.class.cool_id_config&.to_param

      field = CoolId.resolve_cool_id_field(self.class)
      return super if field.to_s == self.class.primary_key.to_s

      self[field].presence&.to_s
    end

    included do
      before_create :set_cool_id
      after_initialize :ensure_cool_id_configured

      private

      # Sets the CoolId for the model instance before creation, per the model's strategy.
      # @return [void]
      def set_cool_id
        id_field = CoolId.resolve_cool_id_field(self.class)
        return unless self[id_field].blank?

        self[id_field] = if self.class.cool_id_strategy == :insert
          self.class.generate_cool_id
        else
          CoolId.generate_probed_id(self.class.cool_id_config)
        end
        @cool_id_generated = true
      end

      # Retries the insert with a new id when the unique index rejects a generated id
      # (:retry_probe and :insert strategies). Runs in a savepoint so the outer transaction stays usable.
      # Note: before_create callbacks run again on each retry.
      def _create_record(*)
        return super unless %i[retry_probe insert].include?(self.class.cool_id_strategy)

        @cool_id_generated = false
        max_retries = self.class.cool_id_config.max_retries || CoolId.max_retries
        attempts = 0
        begin
          self.class.transaction(requires_new: true) { super }
        rescue ActiveRecord::RecordNotUnique => e
          raise unless @cool_id_generated && cool_id_collision?(e)

          attempts += 1
          if attempts >= max_retries
            raise MaxRetriesExceededError, "Failed to generate a unique ID after #{max_retries} attempts"
          end
          self[CoolId.resolve_cool_id_field(self.class)] = self.class.generate_cool_id
          retry
        end
      end

      # Whether the error was caused by a collision on the id field, rather than another unique index.
      # Falls back to false (re-raise) when unsure.
      # @param error [ActiveRecord::RecordNotUnique]
      # @return [Boolean]
      def cool_id_collision?(error)
        field = CoolId.resolve_cool_id_field(self.class).to_s
        table = self.class.table_name
        message = error.message
        constraint = error.cause.try(:result).try(:error_field, PG::Result::PG_DIAG_CONSTRAINT_NAME) if defined?(PG::Result)

        index_names = self.class.connection.indexes(table)
          .select { |index| index.unique && Array(index.columns).map(&:to_s) == [field] }
          .map(&:name)
        index_names << "#{table}_pkey" if field == self.class.primary_key.to_s

        return index_names.include?(constraint) if constraint

        message.include?("#{table}.#{field}") ||
          message.include?("Key (#{field})=") ||
          index_names.any? { |name| message.include?(name) }
      end

      # Ensures that CoolId is configured for the model.
      # @raise [NotConfiguredError] If CoolId is not configured and setup is required.
      # @return [void]
      def ensure_cool_id_configured
        if self.class.cool_id_setup_required && self.class.cool_id_config.nil?
          suggested_prefix = self.class.name.downcase[0..2]
          raise NotConfiguredError, "CoolId not configured for #{self.class}. Use 'cool_id' to configure or 'skip_enforce_cool_id' to opt out.\n\ne.g.\n\nclass #{self.class} < ApplicationRecord\n  cool_id prefix: \"#{suggested_prefix}\"\nend"
        end
      end
    end
  end

  # Locates a record by its CoolId.
  # @param id [String] The CoolId to look up.
  # @return [ActiveRecord::Base, nil] The found record, or nil if not found.
  def self.locate(id)
    registry.locate(id)
  end

  # Parses a CoolId into its components.
  # @param id [String] The CoolId to parse.
  # @return [Id, nil] The parsed Id object, or nil if parsing fails.
  def self.parse(id)
    registry.parse(id)
  end
end
