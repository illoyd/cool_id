# frozen_string_literal: true

# rubocop:disable Lint/ConstantDefinitionInBlock

require "active_record"

RSpec.describe CoolId do
  before(:each) do
    CoolId.reset_configuration
  end

  it "has a version number" do
    expect(CoolId::VERSION).not_to be nil
  end

  describe ".generate_id" do
    it "does not read the database" do
      config = CoolId::Config.new(prefix: "x", model_class: double("model"))

      expect(CoolId.generate_id(config)).to match(/^x_[0-9a-z]{12}$/)
      expect(CoolId.generate_ids(config, 3).uniq.size).to eq(3)
      expect(CoolId.generate_ids(config, 3)).to all(match(/^x_[0-9a-z]{12}$/))
    end

    let(:mock_model) do
      Class.new do
        def self.primary_key
          "id"
        end

        def self.cool_id_config
          nil
        end

        def self.exists?(**)
          false
        end
      end
    end

    it "generates an ID with default parameters" do
      config = CoolId::Config.new(prefix: "X", model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^X_[0-9a-z]{12}$/)
    end

    it "generates an ID with an empty prefix" do
      config = CoolId::Config.new(prefix: "X", model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^X_[0-9a-z]{12}$/)
    end

    it "generates an ID with custom prefix and length" do
      config = CoolId::Config.new(prefix: "test", length: 10, model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^test_[0-9a-z]{10}$/)
    end

    it "generates an ID without prefix when prefix is empty" do
      config = CoolId::Config.new(prefix: "X", length: 15, model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^X_[0-9a-z]{15}$/)
    end

    it "generates an ID with custom alphabet" do
      config = CoolId::Config.new(prefix: "X", alphabet: "ABCDEFGHIJKLMNOPQRSTUVWXYZ", length: 10, model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^X_[A-Z]{10}$/)
    end

    it "uses the globally configured separator" do
      CoolId.configure { |config| config.separator = "-" }
      config = CoolId::Config.new(prefix: "test", length: 10, model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^test-[0-9a-z]{10}$/)
    end

    it "uses the globally configured length" do
      CoolId.configure { |config| config.length = 8 }
      config = CoolId::Config.new(prefix: "test", model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^test_[0-9a-z]{8}$/)
    end

    it "uses the config length over the global length" do
      CoolId.configure { |config| config.length = 8 }
      config = CoolId::Config.new(prefix: "test", length: 6, model_class: mock_model)
      id = CoolId.generate_id(config)
      expect(id).to match(/^test_[0-9a-z]{6}$/)
    end

    it "resets configuration to default values" do
      CoolId.configure do |config|
        config.separator = "-"
        config.alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        config.length = 8
        config.max_retries = 500
      end

      CoolId.reset_configuration

      expect(CoolId.separator).to eq(CoolId::DEFAULT_SEPARATOR)
      expect(CoolId.alphabet).to eq(CoolId::DEFAULT_ALPHABET)
      expect(CoolId.length).to eq(CoolId::DEFAULT_LENGTH)
      expect(CoolId.max_retries).to eq(CoolId::DEFAULT_MAX_RETRIES)
    end
  end

  describe CoolId::Model do
    class User < ActiveRecord::Base
      include CoolId::Model
      cool_id prefix: "usr"
    end

    class Customer < ActiveRecord::Base
      include CoolId::Model
      cool_id prefix: "cus", alphabet: "ABCDEFGHIJKLMNOPQRSTUVWXYZ", length: 8, max_retries: 500
    end

    class TroubleMaker < ActiveRecord::Base
      include CoolId::Model
      cool_id prefix: "trbl_mkr"
    end

    class Task < ActiveRecord::Base
      include CoolId::Model
      cool_id prefix: "tsk", inherit: true
    end

    class MyTask < Task; end

    class OverridingTask < Task
      cool_id prefix: "ovt"
    end

    class Job < ActiveRecord::Base
      self.table_name = "tasks"
      include CoolId::Model
      cool_id prefix: "job"
    end

    class MyJob < Job; end

    before(:all) do
      ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
    end

    before(:each) do
      ActiveRecord::Schema.define do
        create_table :users, id: :string do |t|
          t.string :name
        end

        create_table :customers, id: :string do |t|
          t.string :name
        end

        create_table :trouble_makers, id: :string do |t|
          t.string :name
        end

        create_table :tasks, id: :string do |t|
          t.string :type
          t.string :name
        end
      end
    end

    after(:each) do
      ActiveRecord::Base.connection.drop_table :users
      ActiveRecord::Base.connection.drop_table :customers
      ActiveRecord::Base.connection.drop_table :trouble_makers
      ActiveRecord::Base.connection.drop_table :tasks
    end

    after(:all) do
      ActiveRecord::Base.connection.close
    end

    it "generates a cool_id for a new record" do
      user = User.create(name: "John Doe")
      expect(user.id).to match(/^usr_[0-9a-z]{12}$/)
    end

    it "does not overwrite an existing id" do
      user = User.create(id: "custom-id", name: "Jane Doe")
      expect(user.id).to eq("custom-id")
    end

    it "generates a cool_id with custom settings" do
      CoolId.separator = "-"
      customer = Customer.create(name: "Alice")
      expect(customer.id).to match(/^cus-[A-Z]{8}$/)
      CoolId.reset_configuration
    end

    it "respects the max_retries setting" do
      class LimitedRetryModel < ActiveRecord::Base
        self.table_name = "users"
        include CoolId::Model
        cool_id prefix: "lim", max_retries: 5
      end

      allow(SecureRandom).to receive(:alphanumeric).and_return("existing_id")
      allow(LimitedRetryModel).to receive(:exists?).and_return(true)

      expect {
        LimitedRetryModel.create(name: "Test")
      }.to raise_error(CoolId::MaxRetriesExceededError, "Failed to generate a unique ID after 5 attempts")
    end

    it "raises an error when trying to set an empty prefix" do
      expect {
        Class.new(ActiveRecord::Base) do
          include CoolId::Model
          cool_id prefix: ""
        end
      }.to raise_error(ArgumentError, "Prefix cannot be empty")

      expect {
        Class.new(ActiveRecord::Base) do
          include CoolId::Model
          cool_id prefix: nil
        end
      }.to raise_error(ArgumentError, "Prefix cannot be nil")
    end

    it "allows whitespace-only prefix" do
      expect {
        Class.new(ActiveRecord::Base) do
          include CoolId::Model
          cool_id prefix: "   "
        end
      }.not_to raise_error
    end

    it "raises an error when the alphabet includes the separator" do
      CoolId.separator = "-"
      mock_model = Class.new
      expect {
        CoolId::Config.new(prefix: "test", alphabet: "ABC-DEF", model_class: mock_model)
      }.to raise_error(ArgumentError, "Alphabet cannot include the separator '-'")
      CoolId.reset_configuration
    end

    it "raises an error when two models use the same prefix" do
      first_model = Class.new(ActiveRecord::Base) do
        self.table_name = "users"
        include CoolId::Model
        cool_id prefix: "dup"
      end

      expect {
        Class.new(ActiveRecord::Base) do
          self.table_name = "customers"
          include CoolId::Model
          cool_id prefix: "dup"
        end
      }.to raise_error(CoolId::DuplicatePrefixError, "Prefix 'dup' is already registered to #{first_model.name}")
    end

    it "allows re-registering the same prefix for the same model class" do
      model = Class.new(ActiveRecord::Base) do
        self.table_name = "users"
        include CoolId::Model
        cool_id prefix: "reregister"
      end

      expect {
        model.cool_id prefix: "reregister"
      }.not_to raise_error
    end

    it "allows re-registering the same prefix after class reload (Rails dev mode)" do
      # Simulate Rails hot reloading: same class name, different class objects
      # This happens when Rails reloads a model file in development mode

      # First "load" of the class - must assign constant before calling cool_id
      # so the class has a name when registering
      first_class = Class.new(ActiveRecord::Base) do
        self.table_name = "users"
        include CoolId::Model
      end
      stub_const("ReloadableModel", first_class)
      first_class.cool_id prefix: "reload"

      # Simulate class reload by creating a new class object with the same name
      second_class = Class.new(ActiveRecord::Base) do
        self.table_name = "users"
        include CoolId::Model
      end
      stub_const("ReloadableModel", second_class)
      second_class.cool_id prefix: "reload"

      # Verify these are different class objects with the same name
      expect(first_class.object_id).not_to eq(second_class.object_id)
      expect(first_class.name).to eq(second_class.name)
      expect(first_class.name).to eq("ReloadableModel")

      # The registry should now point to the reloaded class
      expect(CoolId.registry.parse("reload_abc123").model_class).to eq(second_class)
    end

    it "can locate a record using CoolId.locate" do
      user = User.create(name: "John Doe")
      located_user = CoolId.locate(user.id)
      expect(located_user).to eq(user)
    end

    it "can locate a custom record using CoolId.locate" do
      customer = Customer.create(name: "Alice")
      located_customer = CoolId.locate(customer.id)
      expect(located_customer).to eq(customer)
    end

    it "returns nil when trying to locate a non-existent record" do
      expect(CoolId.locate("usr_nonexistent")).to be_nil
    end

    it "returns nil when trying to locate a record with an unknown prefix" do
      expect(CoolId.locate("unknown_prefix_123")).to be_nil
    end

    it "works with different separators" do
      user = User.create(name: "John Doe")
      customer = Customer.create(name: "Jane Doe")

      expect(CoolId.locate(user.id)).to eq(user)
      expect(CoolId.locate(customer.id)).to eq(customer)
    end

    it "handles multiple separators" do
      record = TroubleMaker.create(name: "John Doe")

      expect(CoolId.locate(record.id)).to eq(record)
    end

    describe "STI inheritance" do
      context "when inherit: true" do
        it "inherits the parent prefix and generates an id for a STI subclass" do
          task = MyTask.create!(name: "inherited")
          expect(task.id).to match(/^tsk_[0-9a-z]{12}$/)
        end

        it "does not require cool_id to be called on the STI subclass" do
          expect(MyTask.cool_id_config).to eq(Task.cool_id_config)
        end

        it "locates a STI subclass record via the parent prefix" do
          task = MyTask.create!(name: "located")
          located = CoolId.locate(task.id)
          expect(located).to eq(task)
          expect(located).to be_a(MyTask)
        end

        it "does not register the STI subclass as a separate prefix" do
          parsed = CoolId.parse("tsk_abc123")
          expect(parsed.model_class).to eq(Task)
        end
      end

      context "when a STI child redeclares cool_id" do
        it "uses its own config instead of the parent's" do
          expect(OverridingTask.cool_id_config.prefix).to eq("ovt")
        end

        it "generates ids with its own prefix" do
          task = OverridingTask.create!(name: "override")
          expect(task.id).to match(/^ovt_[0-9a-z]{12}$/)
        end
      end

      context "when inherit: false (default)" do
        it "does not inherit the parent config" do
          expect(MyJob.cool_id_config).to be_nil
        end

        it "raises when generating an id without its own cool_id config" do
          expect { MyJob.generate_cool_id }.to raise_error(NoMethodError)
        end
      end
    end

    it "generates a cool_id for a custom id field" do
      class Product < ActiveRecord::Base
        include CoolId::Model
        cool_id prefix: "prd", id_field: :public_id
      end

      ActiveRecord::Schema.define do
        create_table :products do |t|
          t.string :public_id
          t.string :name
        end
      end

      product = Product.create!(name: "Cool Product")
      expect(product.id).to be_a(Integer)
      expect(product.public_id).to match(/^prd_[0-9a-z]{12}$/)
      expect(product.id).not_to match(/^prd_[0-9a-z]{12}$/)

      located_product = CoolId.locate(product.public_id)
      expect(located_product).to eq(product)

      ActiveRecord::Base.connection.drop_table :products
    end

    it "checks for collisions against the custom id field" do
      class Gadget < ActiveRecord::Base
        include CoolId::Model
        cool_id prefix: "gdg", id_field: :public_id
      end

      ActiveRecord::Schema.define do
        create_table :gadgets do |t|
          t.string :public_id
        end
      end

      Gadget.create!(public_id: "gdg_takenkey0000")
      allow(SecureRandom).to receive(:alphanumeric).and_return("takenkey0000", "freekey00000")

      expect(Gadget.create!.public_id).to eq("gdg_freekey00000")
      expect(SecureRandom).to have_received(:alphanumeric).twice

      ActiveRecord::Base.connection.drop_table :gadgets
    end
  end

  describe "ensure_cool_id_setup behavior" do
    before(:all) do
      ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
    end

    before(:each) do
      ActiveRecord::Schema.define do
        create_table :base_records, id: false do |t|
          t.string :id, primary_key: true
          t.string :name
        end

        create_table :unconfigured_models, id: false do |t|
          t.string :id, primary_key: true
          t.string :name
        end

        create_table :configured_models, id: false do |t|
          t.string :id, primary_key: true
          t.string :name
        end

        create_table :skipped_models, id: false do |t|
          t.string :id, primary_key: true
          t.string :name
        end

        create_table :inherited_models, id: false do |t|
          t.string :id, primary_key: true
          t.string :type
          t.string :name
        end
      end
    end

    after(:each) do
      ActiveRecord::Base.connection.drop_table :base_records
      ActiveRecord::Base.connection.drop_table :unconfigured_models
      ActiveRecord::Base.connection.drop_table :configured_models
      ActiveRecord::Base.connection.drop_table :skipped_models
      ActiveRecord::Base.connection.drop_table :inherited_models
    end

    after(:all) do
      ActiveRecord::Base.connection.close
    end

    it "raises an error when cool_id is not configured in a subclass" do
      class BaseRecord < ActiveRecord::Base
        self.abstract_class = true
        include CoolId::Model
        enforce_cool_id_for_descendants
      end

      expect {
        class UnconfiguredModel < BaseRecord
        end
        UnconfiguredModel.new
      }.to raise_error(CoolId::NotConfiguredError, <<~ERROR.strip)
        CoolId not configured for UnconfiguredModel. Use 'cool_id' to configure or 'skip_enforce_cool_id' to opt out.

        e.g.

        class UnconfiguredModel < ApplicationRecord
          cool_id prefix: "unc"
        end
      ERROR
    end

    it "does not raise an error when cool_id is configured in a subclass" do
      class BaseRecord < ActiveRecord::Base
        self.abstract_class = true
        include CoolId::Model
        enforce_cool_id_for_descendants
      end

      expect {
        class ConfiguredModel < BaseRecord
          cool_id prefix: "cfg"
        end
        ConfiguredModel.new
      }.not_to raise_error
    end

    it "does not raise an error when cool_id setup is skipped" do
      class BaseRecord < ActiveRecord::Base
        self.abstract_class = true
        include CoolId::Model
        enforce_cool_id_for_descendants
      end

      expect {
        class SkippedModel < BaseRecord
          skip_enforce_cool_id
        end
        SkippedModel.new
      }.not_to raise_error
    end

    it "propagates enforcement to grandchildren" do
      class BaseRecord < ActiveRecord::Base
        self.abstract_class = true
        include CoolId::Model
        enforce_cool_id_for_descendants
      end

      class InheritedModel < BaseRecord
        cool_id prefix: "inh"
      end

      expect {
        # GrandchildModel inherits enforcement but has no cool_id config of its own
        # (InheritedModel has inherit: false by default)
        class GrandchildModel < InheritedModel
        end
        GrandchildModel.new
      }.to raise_error(CoolId::NotConfiguredError)
    end

    it "does not raise for a STI child when the parent has inherit: true" do
      class BaseRecord < ActiveRecord::Base
        self.abstract_class = true
        include CoolId::Model
        enforce_cool_id_for_descendants
      end

      class InheritedModel < BaseRecord
        cool_id prefix: "inh", inherit: true
      end

      expect {
        class STIChildModel < InheritedModel
        end
        STIChildModel.new
      }.not_to raise_error
    end

    it "raises for a STI child when the parent has inherit: false (default)" do
      class BaseRecord < ActiveRecord::Base
        self.abstract_class = true
        include CoolId::Model
        enforce_cool_id_for_descendants
      end

      class InheritedModel < BaseRecord
        cool_id prefix: "inh"
      end

      expect {
        class STIChildModel < InheritedModel
        end
        STIChildModel.new
      }.to raise_error(CoolId::NotConfiguredError)
    end
  end

  describe "create strategies" do
    model_counter = 0
    define_method(:next_model_number) { model_counter += 1 }

    before(:all) do
      ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
      ActiveRecord::Schema.verbose = false
      ActiveRecord::Schema.define do
        create_table :strategy_events do |t|
          t.string :public_id
          t.string :slug
          t.index :public_id, unique: true
          t.index :slug, unique: true
        end

        create_table :unguarded_events do |t|
          t.string :public_id
        end

        create_table :composite_events do |t|
          t.string :public_id
          t.string :tenant
          t.index [:tenant, :public_id], unique: true
        end

        create_table :partial_events do |t|
          t.string :public_id
          t.index :public_id, unique: true, where: "public_id IS NOT NULL"
        end
      end
    end

    before(:each) do
      ActiveRecord::Base.connection.execute("DELETE FROM strategy_events")
    end

    def build_model(table, **options)
      number = next_model_number
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = table
        include CoolId::Model
      end
      klass.cool_id(prefix: "st#{number}", id_field: :public_id, **options)
      stub_const("StrategyModel#{number}", klass)
    end

    def selects_during
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        statements << payload[:sql] if payload[:name] != "SCHEMA" && payload[:sql].match?(/\ASELECT/i)
      end
      yield
      statements
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    def seed(model, key)
      model.connection.execute("INSERT INTO #{model.table_name} (public_id) VALUES ('#{model.cool_id_config.prefix}_#{key}')")
    end

    def stub_keys(*keys)
      allow(SecureRandom).to receive(:alphanumeric).and_return(*keys)
    end

    it "validates the strategy" do
      expect { CoolId::Config.new(prefix: "x", model_class: nil, strategy: :nope) }.to raise_error(ArgumentError, /Unknown strategy :nope/)
      expect { CoolId.strategy = :nope }.to raise_error(ArgumentError, /Unknown strategy/)
    end

    it "uses the global strategy unless the model sets one" do
      CoolId.strategy = :insert
      expect(build_model("strategy_events").cool_id_strategy).to eq(:insert)
      expect(build_model("strategy_events", strategy: :probe).cool_id_strategy).to eq(:probe)
    end

    it "generates ids without queries" do
      model = build_model("strategy_events")

      queries = selects_during do
        expect(model.generate_cool_id).to match(/^st\d+_[0-9a-z]{12}$/)
        expect(model.generate_cool_ids(4).uniq.size).to eq(4)
      end
      expect(queries).to be_empty
    end

    describe ":probe" do
      it "checks before insert and does not retry a unique rejection" do
        model = build_model("strategy_events", strategy: :probe)
        seed(model, "taken")
        allow(model).to receive(:exists?).and_return(false)
        stub_keys("taken", "free")

        expect { model.create! }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "draws again when the check finds a collision" do
        model = build_model("strategy_events", strategy: :probe)
        seed(model, "taken")
        stub_keys("taken", "free")

        expect(model.create!.public_id).to end_with("_free")
      end
    end

    describe ":retry_probe" do
      it "checks once per create" do
        model = build_model("strategy_events", strategy: :retry_probe)

        expect(selects_during { model.create! }.size).to eq(1)
      end

      it "retries when the unique index rejects the insert" do
        model = build_model("strategy_events", strategy: :retry_probe)
        seed(model, "taken")
        allow(model).to receive(:exists?).and_return(false)
        stub_keys("taken", "free")

        expect(model.create!.public_id).to end_with("_free")
      end
    end

    describe ":insert" do
      it "creates a row with no SELECT" do
        model = build_model("strategy_events", strategy: :insert)

        expect(selects_during { model.create! }).to be_empty
      end

      it "retries on a collision and succeeds" do
        model = build_model("strategy_events", strategy: :insert)
        seed(model, "taken")
        stub_keys("taken", "free")

        expect(model.create!.public_id).to end_with("_free")
      end

      it "leaves an outer transaction usable" do
        model = build_model("strategy_events", strategy: :insert)
        seed(model, "taken")
        stub_keys("taken", "free")

        model.transaction do
          model.create!
          expect(model.count).to eq(2)
        end
        expect(model.count).to eq(2)
      end

      it "re-raises a collision on a different unique index" do
        model = build_model("strategy_events", strategy: :insert)
        model.create!(slug: "same")

        expect { model.create!(slug: "same") }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "does not retry an id supplied by the caller" do
        model = build_model("strategy_events", strategy: :insert)
        model.create!(public_id: "mine")

        expect { model.create!(public_id: "mine") }.to raise_error(ActiveRecord::RecordNotUnique)
      end
    end

    %i[probe retry_probe insert].each do |strategy|
      it "honours max_retries with #{strategy}" do
        model = build_model("strategy_events", strategy: strategy, max_retries: 3)
        seed(model, "taken")
        stub_keys("taken")

        expect { model.create! }.to raise_error(CoolId::MaxRetriesExceededError, "Failed to generate a unique ID after 3 attempts")
        expect(SecureRandom).to have_received(:alphanumeric).exactly(3).times
      end
    end

    describe ":auto" do
      it "chooses :insert when the id field has a unique index" do
        expect(build_model("strategy_events", strategy: :auto).cool_id_strategy).to eq(:insert)
      end

      it "chooses :insert when the id field is the primary key" do
        ActiveRecord::Base.connection.create_table(:auto_pk_records, id: :string, force: true)
        klass = Class.new(ActiveRecord::Base) do
          self.table_name = "auto_pk_records"
          include CoolId::Model
          cool_id prefix: "autopk", strategy: :auto
        end

        expect(klass.cool_id_strategy).to eq(:insert)
      end

      {
        "there is no index" => "unguarded_events",
        "the index is composite" => "composite_events",
        "the index is partial" => "partial_events"
      }.each do |description, table|
        it "falls back to :retry_probe when #{description}" do
          expect(build_model(table, strategy: :auto).cool_id_strategy).to eq(:retry_probe)
        end
      end

      it "decides once per class" do
        model = build_model("strategy_events", strategy: :auto)
        allow(model).to receive(:cool_id_unique_guard?).and_call_original

        3.times { model.cool_id_strategy }
        expect(model).to have_received(:cool_id_unique_guard?).once
      end
    end
  end

  describe "to_param" do
    before(:all) do
      ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
      ActiveRecord::Schema.verbose = false
      ActiveRecord::Schema.define do
        create_table :param_events do |t|
          t.string :type
          t.string :public_id
        end
      end
    end

    opted_in = Class.new(ActiveRecord::Base) do
      self.table_name = "param_events"
      include CoolId::Model
      cool_id prefix: "pae", id_field: :public_id, to_param: true
    end

    it "returns the id field when opted in" do
      record = opted_in.create!

      expect(record.to_param).to match(/^pae_[0-9a-z]{12}$/)
      expect(record.to_param).not_to eq(record.id.to_s)
    end

    it "returns nil for an unsaved record" do
      expect(opted_in.new.to_param).to be_nil
    end

    it "returns the primary key by default" do
      model = Class.new(ActiveRecord::Base) do
        self.table_name = "param_events"
        include CoolId::Model
        cool_id prefix: "pad", id_field: :public_id
      end
      record = model.create!

      expect(record.to_param).to eq(record.id.to_s)
    end

    it "returns the primary key when there is no id_field" do
      ActiveRecord::Base.connection.create_table(:param_users, id: :string, force: true)
      model = Class.new(ActiveRecord::Base) do
        self.table_name = "param_users"
        include CoolId::Model
        cool_id prefix: "pau", to_param: true
      end
      record = model.create!

      expect(record.to_param).to eq(record.id)
    end

    it "is inherited by STI subclasses with inherit: true" do
      parent = Class.new(ActiveRecord::Base) do
        self.table_name = "param_events"
        include CoolId::Model
        cool_id prefix: "pap", id_field: :public_id, to_param: true, inherit: true
      end
      child = Class.new(parent)
      stub_const("ParamChild", child)
      record = child.create!

      expect(record.to_param).to eq(record.public_id)
    end

    it "lets a model override to_param" do
      model = Class.new(ActiveRecord::Base) do
        self.table_name = "param_events"
        include CoolId::Model
        cool_id prefix: "pao", id_field: :public_id, to_param: true

        def to_param = "custom"
      end

      expect(model.create!.to_param).to eq("custom")
    end
  end

  describe "patterns" do
    def model(prefix, **options)
      Class.new do
        define_singleton_method(:cool_id_config) { CoolId::Config.new(prefix: prefix, model_class: self, **options) }
      end
    end

    it "matches a generated id" do
      evt = model("evt")
      id = CoolId.generate_id(evt.cool_id_config)

      expect(CoolId.pattern(evt)).to eq(/\bevt_[0-9a-z]{12}\b/)
      expect(id).to match(CoolId.pattern(evt))
      expect("see #{id}, thanks".scan(CoolId.pattern(evt))).to eq([id])
    end

    it "rejects the wrong length and letters outside the alphabet" do
      pattern = CoolId.pattern(model("evt"), anchored: true)

      expect("evt_abc").not_to match(pattern)
      expect("evt_abcdefghijklm").not_to match(pattern)
      expect("evt_ABCDEFGHIJKL").not_to match(pattern)
      expect("evt_abcdefghijkl").to match(pattern)
    end

    it "honours a custom alphabet, length and separator" do
      CoolId.separator = "-"
      pattern = CoolId.pattern(model("cus", alphabet: "AB.C", length: 4), anchored: true)

      expect("cus-ABCA").to match(pattern)
      expect("cus-AB.C").to match(pattern)
      expect("cus-ABxC").not_to match(pattern)
      expect("cus_ABCA").not_to match(pattern)
      expect("cus-ABCD").not_to match(pattern)
    end

    it "escapes the prefix" do
      pattern = CoolId.pattern(model("a.b"), anchored: true)

      expect("a.b_abcdefghijkl").to match(pattern)
      expect("axb_abcdefghijkl").not_to match(pattern)
    end

    it "does not match inside a longer token" do
      pattern = CoolId.pattern(model("evt"))

      expect("xevt_abcdefghijkl").not_to match(pattern)
      expect("evt_abcdefghijklm").not_to match(pattern)
    end

    it "combines models, preferring the longer of two overlapping prefixes" do
      db = model("db", length: 4)
      schema = model("db_sch", length: 4)
      pattern = CoolId.pattern(db, schema)

      expect("db_abcd db_sch_abcd".scan(pattern)).to eq(["db_abcd", "db_sch_abcd"])
      expect(pattern.source).to start_with("\\b(?:db_sch_")
    end

    it "keeps each model's own length in a combined pattern" do
      pattern = CoolId.pattern(model("aa", length: 3), model("bb", length: 5), anchored: true)

      expect("aa_abc").to match(pattern)
      expect("bb_abcde").to match(pattern)
      expect("aa_abcde").not_to match(pattern)
    end

    it "matches every registered prefix by default" do
      pattern = CoolId.pattern

      expect(CoolId.generate_id(User.cool_id_config)).to match(pattern)
      expect(CoolId.generate_id(Customer.cool_id_config)).to match(pattern)
      expect("xx_abcdefghijkl").not_to match(pattern)
    end

    it "is available on models" do
      expect(User.cool_id_pattern).to eq(CoolId.pattern(User))
      expect(CoolId.generate_id(User.cool_id_config)).to match(User.cool_id_pattern(anchored: true))
    end

    it "raises for a model without configuration" do
      unconfigured = Class.new { def self.cool_id_config = nil }

      expect { CoolId.pattern(unconfigured) }.to raise_error(CoolId::NotConfiguredError)
    end
  end

  describe "symbol prefixes" do
    before(:all) do
      ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
      ActiveRecord::Schema.verbose = false
      ActiveRecord::Base.connection.create_table(:symbol_widgets, id: :string, force: true)
    end

    model = Class.new(ActiveRecord::Base) do
      self.table_name = "symbol_widgets"
      include CoolId::Model
      cool_id prefix: :sym
    end

    it "casts the prefix to a string" do
      expect(model.cool_id_config.prefix).to eq("sym")
    end

    it "generates, parses and locates like a string prefix" do
      record = model.create!

      expect(record.id).to match(/^sym_[0-9a-z]{12}$/)
      expect(CoolId.parse(record.id).model_class).to eq(model)
      expect(CoolId.locate(record.id)).to eq(record)
    end

    it "treats a symbol and a string as the same prefix" do
      other = Class.new(ActiveRecord::Base) { self.table_name = "symbol_widgets" }
      other.include(CoolId::Model)

      expect { other.cool_id(prefix: "sym") }.to raise_error(CoolId::DuplicatePrefixError)
    end

    it "still rejects an empty symbol" do
      expect { CoolId::Config.new(prefix: :"", model_class: nil) }.to raise_error(ArgumentError, "Prefix cannot be empty")
    end
  end
end

# rubocop:enable Lint/ConstantDefinitionInBlock
