# cool id

rails apps are given the option of integer ids, uuids or global ids. these are all annoying in their own ways:

- integer ids are guessable, expose how many records you have and are easy to get crossed between tables _“oh i meant profile 123 not user 123...”_
- uuids mostly solve that but are long and ugly in urls which is unforgivible
- global ids are even longer and uglier, they are often base64 encoded so it's annoying to drop into your database to lookup records

enter cool id: use a random string id, with a little prefix like stripe. e.g. `usr_vktd1b5v84lr` for a user, or `prd_vktd1b5v84lr` for a product. cool_id makes this easy to apply to all of your models and doesn't bring in any extra dependencies. your urls will be beautiful.

## usage

### basic id generation

```ruby
class User < ActiveRecord::Base
  include CoolId::Model
  cool_id prefix: "usr"
end

User.create!(name: "...").id
# => "usr_vktd1b5v84lr"
```

### locate records

```ruby
CoolId.locate("usr_vktd1b5v84lr")
# => #<User id: "usr_vktd1b5v84lr", name: "John Doe">
```

### generate ids

e.g. for batch inserts or upserts

```ruby
User.generate_cool_id
# => "usr_vktd1b5v84lr"
```

### parsing ids

```ruby
parsed = CoolId.parse("usr_vktd1b5v84lr")
# => #<struct CoolId::Id key="vktd1b5v84lr", prefix="usr", id="usr_vktd1b5v84lr", model_class=User>

parsed.model_class
# => User
```

### configuration options

it takes parameters to change the alphabet or length

```ruby
class Customer < ActiveRecord::Base
  include CoolId::Model
  cool_id prefix: "cus", alphabet: "ABCDEFGHIJKLMNOPQRSTUVWXYZ", length: 8
end

Customer.create!(name: "...").id
# => "cus_UHNYBINU"
```

and these can be configured globally

```ruby
CoolId.configure do |config|
  config.separator = "-"
  config.alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  config.length = 8
end
```

#### using a different id field

you can use cool_id with a separate field, keeping the default primary key:

```ruby
class Product < ActiveRecord::Base
  include CoolId::Model
  cool_id prefix: "prd", id_field: :public_id
end

product = Product.create!(name: "Cool Product")
product.id  # => 1 (or a uuid or whatever primary key you like)
product.public_id  # => "prd_vktd1b5v84lr"

# locate will find this
CoolId.locate("prd_vktd1b5v84lr")  # => #<Product id: 1, public_id: "prd_vktd1b5v84lr", ...>
```

this approach allows you to avoid exposing your primary keys, read David Bryant Copeland's [Create public-facing unique keys alongside your primary keys](https://naildrivin5.com/blog/2024/08/26/create-public-facing-unique-keys-alongside-your-primary-keys.html) to learn why you might want to do this. it also allows you to adopt cool_id more easily in a project that already has some data.

## installation

add cool_id to your Gemfile:

```bash
bundle add cool_id
```

```ruby
gem "cool_id"
```

don't want to deal with a dependency? copy it into your project:

```
mkdir -p app/lib
curl https://raw.githubusercontent.com/schpet/cool_id/main/lib/cool_id.rb -o app/lib/cool_id.rb
```

### adding cool_id to a single model

use string ids when creating a table

```ruby
create_table :users, id: :string do |t|
  t.string :name
end
```

include the `CoolId::Model` concern in the active record model and set up a prefix

```ruby
class User < ActiveRecord::Base
  include CoolId::Model
  cool_id prefix: "usr"
end
```

note: if you prefer more traditional primary keys (like bigints or uuids) you can use the `id_field` on a different column.

#### keeping the primary key out of urls

with `id_field`, `to_param` still returns the primary key, so `link_to record` and `polymorphic_path` expose it. opt in to return the id field instead:

```ruby
class Product < ActiveRecord::Base
  include CoolId::Model
  cool_id prefix: "prd", id_field: :public_id, to_param: true
end

product_path(product)  # => "/products/prd_vktd1b5v84lr"
```

an unsaved record returns `nil`, as usual. it has no effect when the id field is the primary key, and sti subclasses with `inherit: true` get it too. `find` is unchanged, so look records up with `Product.find_by!(public_id: params[:id])` or `CoolId.locate(params[:id])`.

### using cool_id with single table inheritance

follow the steps above, and for models using single table inheritance, use the `inherit: true` option for child models
to inherit the configuration from the parent model.

child models will not need to designate a unique prefix, while the STI machinery will automatically return a model of
the appropriate subclass.

```ruby
# Parent STI model
class Task < ActiveRecord::Base
  include CoolId::Model
  cool_id prefix: "t", inherit: true
end

# Subclass STI model
class MyTask < Task; end

# Examples
MyTask.create!                  # => #<MyTask id:"t_vktd1b5v84lr">
CoolId.locate("t_vktd1b5v84lr") # => #<MyTask id:"t_vktd1b5v84lr">
```

### collisions and create strategies

a random id can collide with an existing one, and short ids collide sooner (base 36 at 8 characters is ~50% likely to have a collision by ~2 million rows). a strategy decides how that is handled when a record is created:

| strategy | checks before insert | retries on unique index rejection |
| --- | --- | --- |
| `:probe` (default) | yes | no |
| `:retry_probe` | yes | yes |
| `:insert` | no | yes |
| `:auto` | `:insert` if the id field has a unique index, otherwise `:retry_probe` | yes |

```ruby
class Subscription < ActiveRecord::Base
  include CoolId::Model
  cool_id prefix: "sub", id_field: :public_id, length: 8, strategy: :auto
end

# or a global default
CoolId.configure { |config| config.strategy = :auto }
```

- `:probe` runs one `SELECT` per create. two processes can still draw the same id between the check and the insert, so the unique index remains the final guard.
- `:insert` skips the `SELECT`. it relies on a unique index on the id field (the primary key counts), and retries with a new id when the index rejects the insert. only a collision on the id field retries, any other `RecordNotUnique` is raised.
- `:auto` decides on first use, and caches the choice. only a unique, valid, non-partial index on exactly the id field counts, and it logs a warning if it falls back. add the index before relying on it, and restart if you ever drop it.
- every strategy stops after `max_retries`, raising `CoolId::MaxRetriesExceededError`.
- `:retry_probe` and `:insert` run the insert in a savepoint, so an outer transaction stays usable. `before_create` callbacks run again on a retry.

#### generating ids in memory

for `insert_all`, which skips callbacks, generate ids without touching the database:

```ruby
User.generate_cool_id      # => "usr_vktd1b5v84lr"
User.generate_cool_ids(3)  # => ["usr_...", "usr_...", "usr_..."]
```

`insert_all` can't retry a single row, so a collision fails the batch unless you use `unique_by:` and re-run for the missing rows.

### finding ids in text

ids end up in chat transcripts, llm output and logs. build a regex from your models' configuration rather than hard-coding the alphabet and separator:

```ruby
User.cool_id_pattern                # => /\busr_[0-9a-z]{12}\b/
CoolId.pattern(User, Customer)      # one alternation across models
CoolId.pattern                      # every registered prefix

"ask usr_vktd1b5v84lr about it".scan(CoolId.pattern)  # => ["usr_vktd1b5v84lr"]
CoolId.parse($&)                    # => the model and key
```

each model keeps its own alphabet and length, the prefix and separator are escaped, and longer prefixes are tried first so `db` and `db_sch` can't be confused. matches are bounded by word boundaries, so an id inside a longer token doesn't match part of it. pass `anchored: true` (`\A...\z`) to validate a single value.

### using cool_id on all models

you have drank the coolaid. setup rails to use string ids on all new generated migrations

```ruby
# config/initializers/generators.rb
Rails.application.config.generators do |g|
  g.orm :active_record, primary_key_type: :string
end
```

then setup `ApplicationRecord` to include cool id and ensure it's setup in classes that inherit from it

```ruby
# app/models/application_record.rb
class ApplicationRecord < ActiveRecord::Base
  include CoolId::Model
  primary_abstract_class
  enforce_cool_id_for_descendants
end
```

### graphql

if you use the graphql ruby node interface, you can implement [object identification](https://graphql-ruby.org/schema/object_identification)

```ruby
# app/graphql/app_schema.rb
class AppSchema < GraphQL::Schema
  def self.id_from_object(object, type_definition, query_ctx)
    object.id
  end

  def self.object_from_id(id, query_ctx)
    CoolId.locate(id)
  end
end
```
