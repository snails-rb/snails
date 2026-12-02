# Validates the input for a post before the controller writes it.
#
# A form does not write to the database: it copies the request hash into its
# declared fields, runs the rules in declaration order, and returns the ordered
# message list that a 422 body sends.
class PostForm < Snails::Form
  attribute :title, :string
  attribute :body, :string

  FIELDS = %w[title body].each { |n| define_method(n) { read_attribute(n) } }

  validates :title, presence: true
  validates :title, length: { minimum: 3, maximum: 120 }, allow_blank: true
  validates :body, presence: true
  validate :title_cannot_contain_html

  # The scaffold stores plain text, so a title with markup is refused
  # before it reaches the row.
  def title_cannot_contain_html
    return unless title.is_a?(String)

    errors.add(:title, "must not contain HTML") if title.include?("<")
  end
end
