require 'bundler/inline'

gemfile do
  source 'https://rubygems.org'
  gem 'csv', '3.3.0'
  gem 'nokogiri', '1.19.1'
  gem 'rubyzip', '2.3.2'
  gem 'roo'
end

class ItemImporter
  def initialize(file_path, owner_id, resp_id)
    @spreadsheet = Roo::Spreadsheet.open(file_path)
    @owner_pool = InventoryPool.find(owner_id)
    @responsible_pool = InventoryPool.find(resp_id)
  end

  def import!
    @failures = []
    rows = @spreadsheet.sheet(0).parse(headers: true).drop(1)
    rows.each_with_index do |row, idx|
      import_row(row, idx + 2) # +2 because: +1 for header, +1 for 1-indexed
    end
    write_failures
  end

  private

  def import_row(row, row_num)
    # Skip if item with same serial number already exists
    serial = row['items.serial_number']
    if serial.present?
      existing = Item.unscoped.find_by(
        "lower(replace(serial_number, ' ', '')) = lower(replace(?, ' ', ''))",
        row['items.serial_number']
      )
      if existing
        puts "⊘ Row #{row_num}: #{existing.inventory_code} (serial #{serial} exists, skipped)"
        return
      end
    end

    model = find_or_create_model(row)
    create_model_properties(model, row)
    room = Room.find_by(id: row['items.room_id'])

    item = Item.new(
      model: model,
      room: room,
      serial_number: row['items.serial_number'],
      invoice_date: parse_date(row['items.invoice_date']),
      note: row['items.note'],
      owner: @owner_pool,
      inventory_pool: @responsible_pool
    )

    if item.save
      puts "✓ Row #{row_num}: #{item.inventory_code}"
    else
      error = "Row #{row_num}: #{row['models.product']} - #{item.errors.full_messages.join(', ')}"
      puts "✗ #{error}"
      @failures << error
    end
  end

  def write_failures
    return if @failures.empty?
    File.write('./tmp/import_errors.txt', @failures.join("\n"))
    puts "\n#{@failures.size} failures written to ./tmp/import_errors.txt"
  end

  def find_or_create_model(row)
    model = Model.find_or_initialize_by(
      product: row['models.product'],
      version: row['models.version']
    )
    model.manufacturer ||= row['models.manufacturer']
    model.save! if model.new_record?
    model
  end

  def create_model_properties(model, row)
    row.each do |key, value|
      next unless key&.start_with?('properties: ')
      next if value.blank? || value == 'false' || value == false

      property_key = key.sub('properties: ', '')
      property_value = value == 'true' || value == true ? 'true' : value.to_s

      prop = model.properties.find_or_initialize_by(key: property_key)
      prop.value = property_value
      prop.save!
    end
  end

  def parse_date(date_value)
    return nil if date_value.blank?
    date_value.is_a?(Date) ? date_value : Date.parse(date_value.to_s)
  rescue ArgumentError
    nil
  end
end

# Usage:
owner_pool = InventoryPool.find_by(name: 'WSL-Inventar')
responsible_pool = InventoryPool.find_by(name: 'WSL-Ausstattung')
importer = ItemImporter.new("#{ENV['CSV_DIR_PATH']}/import.xlsx", owner_pool.id, responsible_pool.id)
importer.import!
