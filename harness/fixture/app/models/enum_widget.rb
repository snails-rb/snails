class EnumWidget < Sqlx::Base
  def self.table_name = "enum_widgets"

  STATUS = enum(:status, draft: 0, published: 1, archived: 2)
end
