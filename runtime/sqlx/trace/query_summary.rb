# frozen_string_literal: true

module Sqlx
  module Trace
    # The low-cardinality DB span summary: the operation and the targets this
    # parser recognizes, in the order the statement names them. A string
    # literal or comment never becomes an operation or target because the
    # lexer drops both before the builder sees a token.
    #
    # @api internal
    module QuerySummary
      SUMMARY_LIMIT = 255
      OBJECT_KEYWORDS = "TABLE INDEX VIEW TRIGGER SCHEMA DATABASE EXTENSION SEQUENCE TYPE FUNCTION PROCEDURE".split(" ")
      CLAUSE_KEYWORDS = "WHERE GROUP ORDER LIMIT OFFSET HAVING WINDOW QUALIFY RETURNING UNION INTERSECT EXCEPT JOIN INNER LEFT RIGHT FULL OUTER CROSS NATURAL ON USING SET VALUES SELECT FROM INTO FOR AS TABLESAMPLE LATERAL WITH FETCH".split(" ")

      # Build the summary for one statement, or return nil when its first
      # operation is not a SQL command this runtime knows.
      #
      # @api internal
      # @param sql [String] the statement as the caller wrote it
      # @param system [String] `sqlite` or `postgresql`
      # @return [String, nil] the summary, or nil when the statement is empty
      #   or its operation is unknown
      # @raise [ArgumentError] sql is not a String
      # @example
      #   Sqlx::Trace::QuerySummary.summary("SELECT * FROM posts", "sqlite")
      #   # => "SELECT posts"
      def self.summary(sql, system)
        if !sql.is_a?(String)
          raise ArgumentError, "QuerySummary expects a String, got " + sql.class.name
        end
        tokens = Lexer.new(sql, system).tokens
        return nil if tokens.empty?
        SummaryBuilder.new(tokens).summary
      end

      # Turn SQL text into the tokens the summary builder needs. Words and
      # quoted identifiers keep their original spelling; string literals, comments,
      # and operators are dropped. Offsets are byte offsets because an
      # identifier may carry UTF-8 and `getbyte` does not agree with a character
      # index.
      #
      # @api internal
      class Lexer
        SINGLE_QUOTE = 39
        DOUBLE_QUOTE = 34
        BACKTICK = 96
        OPEN_BRACKET = 91
        CLOSE_BRACKET = 93
        OPEN_PAREN = 40
        CLOSE_PAREN = 41
        COMMA = 44
        SEMICOLON = 59
        DOT = 46
        DOLLAR = 36
        HYPHEN = 45
        SLASH = 47
        STAR = 42
        BACKSLASH = 92

        def initialize(sql, system)
          @sql = sql
          @system = system
          @length = sql.bytesize
          @position = 0
          @tokens = []
        end

        def tokens
          while @position < @length
            byte = @sql.getbyte(@position)
            if whitespace_byte?(byte)
              @position += 1
            elsif byte == HYPHEN && byte_at(@position + 1) == HYPHEN
              skip_line_comment
            elsif byte == SLASH && byte_at(@position + 1) == STAR
              skip_block_comment
            elsif byte == SINGLE_QUOTE
              skip_single_quoted_string
            elsif dollar_quote_start?
              skip_dollar_quoted_string
            elsif byte == DOUBLE_QUOTE
              read_quoted_identifier(DOUBLE_QUOTE)
            elsif byte == BACKTICK
              read_quoted_identifier(BACKTICK)
            elsif byte == OPEN_BRACKET
              read_bracket_identifier
            elsif byte == OPEN_PAREN
              add_punctuation(:open_paren, "(")
            elsif byte == CLOSE_PAREN
              add_punctuation(:close_paren, ")")
            elsif byte == COMMA
              add_punctuation(:comma, ",")
            elsif byte == SEMICOLON
              add_punctuation(:semicolon, ";")
            elsif byte == DOT
              add_punctuation(:dot, ".")
            elsif word_byte?(byte)
              read_word
            else
              @position += 1
            end
          end
          @tokens
        end

        private

        def add_punctuation(kind, text)
          @tokens << [ kind, text ]
          @position += 1
        end

        def read_word
          start = @position
          while @position < @length && word_byte?(@sql.getbyte(@position))
            @position += 1
          end
          @tokens << [ :word, @sql.byteslice(start, @position - start).to_s ]
        end

        # A quoted identifier keeps its quotes and doubled-quote escapes so
        # the summary shows the name as the statement wrote it.
        def read_quoted_identifier(quote)
          start = @position
          @position += 1
          while @position < @length
            byte = @sql.getbyte(@position)
            if byte == quote
              if byte_at(@position + 1) == quote
                @position += 2
              else
                @position += 1
                break
              end
            else
              @position += 1
            end
          end
          @tokens << [ :identifier, @sql.byteslice(start, @position - start).to_s ]
        end

        def read_bracket_identifier
          start = @position
          @position += 1
          while @position < @length
            byte = @sql.getbyte(@position)
            if byte == CLOSE_BRACKET
              if byte_at(@position + 1) == CLOSE_BRACKET
                @position += 2
              else
                @position += 1
                break
              end
            else
              @position += 1
            end
          end
          @tokens << [ :identifier, @sql.byteslice(start, @position - start).to_s ]
        end

        def skip_line_comment
          while @position < @length && @sql.getbyte(@position) != 10
            @position += 1
          end
        end

        def skip_block_comment
          depth = 1
          nested = @system == "postgresql"
          @position += 2
          while @position < @length && depth > 0
            byte = @sql.getbyte(@position)
            if nested && byte == SLASH && byte_at(@position + 1) == STAR
              depth += 1
              @position += 2
            elsif byte == STAR && byte_at(@position + 1) == SLASH
              depth -= 1
              @position += 2
            else
              @position += 1
            end
          end
        end

        def skip_single_quoted_string
          quote = @position
          @position += 1
          backslash_escapes = backslash_escaped_string?(quote)
          while @position < @length
            byte = @sql.getbyte(@position)
            if backslash_escapes && byte == BACKSLASH
              @position += 2
            elsif byte == SINGLE_QUOTE
              if byte_at(@position + 1) == SINGLE_QUOTE
                @position += 2
              else
                @position += 1
                return
              end
            else
              @position += 1
            end
          end
        end

        # PostgreSQL `E'...'` and `U&'...'` strings use backslash escapes;
        # ordinary strings end at the next single quote (doubled quotes aside).
        def backslash_escaped_string?(quote)
          before = byte_at(quote - 1)
          if before == 69 || before == 101
            return true
          end
          before == 38 && (byte_at(quote - 2) == 85 || byte_at(quote - 2) == 117)
        end

        # A PostgreSQL dollar-quoted string starts with `$tag$` and ends at
        # the same tag. `$1` is a placeholder, not a string start.
        def dollar_quote_start?
          return false if @system != "postgresql" || @sql.getbyte(@position) != DOLLAR
          previous = byte_at(@position - 1)
          return false if !previous.nil? && word_byte?(previous)
          next_byte = byte_at(@position + 1)
          return false if next_byte.nil?
          return true if next_byte == DOLLAR

          tag_end = @position + 1
          while tag_end < @length && tag_byte?(@sql.getbyte(tag_end))
            tag_end += 1
          end
          tag_end > @position + 1 && byte_at(tag_end) == DOLLAR
        end

        def skip_dollar_quoted_string
          tag_end = @position + 1
          tag_end += 1 while tag_end < @length && tag_byte?(@sql.getbyte(tag_end))
          tag = @sql.byteslice(@position, tag_end - @position + 1).to_s
          close = @sql.byteindex(tag, tag_end + 1)
          if close.nil?
            @position = @length
          else
            @position = close + tag.bytesize
          end
        end

        def byte_at(index)
          return nil if index < 0 || index >= @length
          @sql.getbyte(index)
        end

        def whitespace_byte?(byte)
          byte <= 32
        end

        def tag_byte?(byte)
          return false if byte.nil?
          (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) ||
            (byte >= 97 && byte <= 122) || byte == 95
        end

        def word_byte?(byte)
          return false if byte.nil?
          (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) ||
            (byte >= 97 && byte <= 122) || byte == 95 || byte == DOLLAR ||
            byte >= 128
        end
      end

      # Consume the token stream statement by statement. A statement shape the
      # builder does not understand contributes no parts, so the caller falls
      # back to the DB system name instead of publishing a wrong summary.
      #
      # @api internal
      class SummaryBuilder
        def initialize(tokens)
          @tokens = tokens
          @position = 0
          @parts = []
          @built = false
        end

        def summary
          build
          text = join_parts(@parts)
          cap(text)
        end

        def parts
          build
          @parts
        end

        private

        def build
          return if @built
          @built = true
          while !at_end?
            @position += 1 while semicolon?
            break if at_end?

            saved = @parts
            @parts = []
            parse_statement
            statement_parts = @parts
            @parts = saved
            next if statement_parts.empty?

            @parts << ";" if !@parts.empty?
            @parts.concat(statement_parts)
          end
        end

        def parse_statement
          return if at_end? || semicolon?

          if open_paren?
            parse_subquery
          elsif word?("WITH")
            parse_with
          elsif word?("SELECT")
            parse_select
          elsif word?("INSERT")
            parse_insert
          elsif word?("UPDATE")
            parse_update
          elsif word?("DELETE")
            parse_delete
          elsif word?("REPLACE")
            parse_replace
          elsif word?("TRUNCATE")
            parse_truncate
          elsif word?("CREATE")
            parse_object_statement
          elsif word?("ALTER")
            parse_object_statement
          elsif word?("DROP")
            parse_object_statement
          elsif word?("MERGE")
            parse_merge
          elsif word?("CALL") || word?("EXEC") || word?("EXECUTE")
            parse_call
          elsif word?("EXPLAIN")
            parse_explain
          elsif word?("VALUES")
            append_operation(peek_text)
          elsif word?("PRAGMA") || word?("VACUUM") || word?("ATTACH") ||
                word?("DETACH") || word?("BEGIN") || word?("COMMIT") ||
                word?("ROLLBACK")
            append_operation(peek_text)
          end

          skip_to_statement_end
        end

        def parse_with
          @position += 1
          @position += 1 if word?("RECURSIVE")

          loop do
            @position += 1 if word_or_identifier?
            skip_balanced_parens if open_paren?
            @position += 1 if word?("AS")
            @position += 2 if word?("NOT") && word_after?("MATERIALIZED")
            @position += 1 if word?("MATERIALIZED")
            break if at_end? || semicolon?

            if open_paren? && subquery_start?
              parse_subquery
            elsif open_paren?
              skip_balanced_parens
            else
              break
            end
            break if at_end? || semicolon?
            break if !comma?

            @position += 1
          end
          parse_statement if !at_end? && !semicolon?
        end

        def parse_select
          append_operation(peek_text)
          depth = 0
          while !at_end?
            kind = peek_kind
            if kind == :open_paren
              depth += 1
              @position += 1
            elsif kind == :close_paren
              depth -= 1 if depth > 0
              @position += 1
            elsif kind == :semicolon && depth == 0
              return
            elsif depth == 0 && word?("FROM")
              @position += 1
              read_target_list
            elsif depth == 0 && word?("JOIN")
              @position += 1
              read_join_target
            elsif depth == 0 && (word?("UNION") || word?("INTERSECT") || word?("EXCEPT"))
              @position += 1
              @position += 1 if word?("ALL")
              if word?("SELECT")
                parse_select
                return
              end
              parse_subquery if open_paren? && subquery_start?
            else
              @position += 1
            end
          end
        end

        def parse_insert
          append_operation(peek_text)
          @position += 1
          while !at_end?
            if word?("INTO")
              @position += 1
              @position += 1 if word?("ONLY")
              append_target(read_target)
              skip_balanced_parens if open_paren?
              break
            elsif word?("SELECT") || open_paren? || semicolon?
              break
            end
            @position += 1
          end

          depth = 0
          while !at_end?
            kind = peek_kind
            if kind == :open_paren
              depth += 1
              @position += 1
            elsif kind == :close_paren
              depth -= 1 if depth > 0
              @position += 1
            elsif kind == :semicolon && depth == 0
              return
            elsif depth == 0 && word?("SELECT")
              parse_select
              return
            else
              @position += 1
            end
          end
        end

        def parse_update
          append_operation(peek_text)
          @position += 1
          if word?("OR")
            @position += 2
          end
          @position += 1 if word?("ONLY")
          append_target(read_target)
          skip_alias
        end

        def parse_delete
          append_operation(peek_text)
          @position += 1
          while !at_end? && !(word?("FROM")) && !semicolon?
            @position += 1
          end
          if word?("FROM")
            @position += 1
            @position += 1 if word?("ONLY")
            append_target(read_target)
          end
        end

        def parse_replace
          append_operation(peek_text)
          @position += 1
          if word?("INTO")
            @position += 1
            append_target(read_target)
          end
        end

        def parse_truncate
          append_operation(peek_text)
          @position += 1
          @position += 1 if word?("TABLE")
          @position += 1 if word?("ONLY")
          append_target(read_target)
        end

        def parse_object_statement
          append_operation(peek_text)
          @position += 1
          while !at_end? && !semicolon?
            break if open_paren?
            break if word_in?(OBJECT_KEYWORDS)
            @position += 1
          end
          if word_in?(OBJECT_KEYWORDS)
            @position += 1
            skip_if_exists
            append_target(read_target)
          end
        end

        def parse_merge
          append_operation(peek_text)
          @position += 1
          while !at_end? && !word?("INTO") && !semicolon?
            @position += 1
          end
          if word?("INTO")
            @position += 1
            append_target(read_target)
          end
        end

        def parse_call
          append_operation(peek_text)
          @position += 1
          append_target(read_target)
        end

        def parse_explain
          append_operation(peek_text)
          @position += 1
          while !at_end?
            if word_in?([ "ANALYZE", "VERBOSE", "QUERY", "PLAN" ])
              @position += 1
            elsif word?("FORMAT")
              @position += 2
            elsif open_paren?
              skip_balanced_parens
            else
              break
            end
          end
          parse_statement if !at_end? && !semicolon?
        end

        def read_target_list
          loop do
            @position += 1 if word?("ONLY") || word?("LATERAL")
            if open_paren? && subquery_start?
              parse_subquery
            else
              append_target(read_target)
              skip_balanced_parens if open_paren?
            end
            skip_alias
            break if !comma?

            @position += 1
          end
        end

        def read_join_target
          @position += 1 if word?("LATERAL")
          if open_paren? && subquery_start?
            parse_subquery
          else
            append_target(read_target)
            skip_balanced_parens if open_paren?
          end
          skip_alias
        end

        # Read a bare or dotted identifier. Quoted identifiers stay one token
        # and keep their quotes; `public.posts` stays one target.
        def read_target
          return nil if at_end?
          kind = peek_kind
          return nil if kind != :word && kind != :identifier

          target = peek_text
          @position += 1
          while peek_kind == :dot
            @position += 1
            break if peek_kind != :word && peek_kind != :identifier

            target = target + "." + peek_text
            @position += 1
          end
          target
        end

        # An alias is not part of the summary target. A bare alias is skipped
        # only when it is not the next clause keyword.
        def skip_alias
          if word?("AS")
            @position += 1
            @position += 1 if word_or_identifier?
          elsif word_or_identifier? && !word_in?(CLAUSE_KEYWORDS)
            @position += 1
          end
        end

        def skip_if_exists
          if word?("IF")
            @position += 1
            @position += 1 if word?("NOT")
            @position += 1 if word?("EXISTS")
          end
        end

        def skip_balanced_parens
          depth = 0
          while !at_end?
            kind = peek_kind
            if kind == :open_paren
              depth += 1
            elsif kind == :close_paren
              depth -= 1
              if depth == 0
                @position += 1
                return
              end
            end
            @position += 1
          end
        end

        def parse_subquery
          close = matching_paren_index
          if close <= @position
            @position = @tokens.length
            return
          end
          inner = @tokens[@position + 1, close - @position - 1]
          nested = SummaryBuilder.new(inner)
          @parts.concat(nested.parts)
          @position = close + 1
        end

        def matching_paren_index
          depth = 0
          i = @position
          while i < @tokens.length
            kind = @tokens[i][0]
            if kind == :open_paren
              depth += 1
            elsif kind == :close_paren
              depth -= 1
              return i if depth == 0
            end
            i += 1
          end
          @tokens.length - 1
        end

        def subquery_start?
          return false if peek_kind != :open_paren
          return false if @position + 1 >= @tokens.length

          next_token = @tokens[@position + 1]
          next_token[0] == :word && (next_token[1].upcase == "SELECT" || next_token[1].upcase == "WITH")
        end

        def skip_to_statement_end
          depth = 0
          while !at_end?
            kind = peek_kind
            if kind == :open_paren
              depth += 1
            elsif kind == :close_paren
              depth -= 1 if depth > 0
            elsif kind == :semicolon && depth == 0
              return
            end
            @position += 1
          end
        end

        def append_operation(text)
          @parts << text
        end

        def append_target(text)
          @parts << text if !text.nil? && !text.empty?
        end

        def join_parts(parts)
          text = ""
          parts.each do |part|
            if part == ";"
              text = text + "; "
            else
              text = text + " " if !text.empty? && !text.end_with?(" ")
              text = text + part
            end
          end
          text
        end

        def cap(text)
          parts = @parts.dup
          while !parts.empty?
            text = join_parts(parts)
            return text if text.length <= SUMMARY_LIMIT
            parts.pop
          end
          nil
        end

        def at_end?
          @position >= @tokens.length
        end

        def peek_kind
          return nil if at_end?
          @tokens[@position][0]
        end

        def peek_text
          return "" if at_end?
          @tokens[@position][1]
        end

        def semicolon?
          peek_kind == :semicolon
        end

        def comma?
          peek_kind == :comma
        end

        def open_paren?
          peek_kind == :open_paren
        end

        def word_or_identifier?
          kind = peek_kind
          kind == :word || kind == :identifier
        end

        def word?(keyword)
          return false if peek_kind != :word
          peek_text.upcase == keyword
        end

        def word_after?(keyword)
          return false if @position + 1 >= @tokens.length
          token = @tokens[@position + 1]
          token[0] == :word && token[1].upcase == keyword
        end

        def word_in?(keywords)
          return false if peek_kind != :word
          text = peek_text.upcase
          i = 0
          while i < keywords.length
            return true if keywords[i] == text
            i += 1
          end
          false
        end
      end

      private_constant :Lexer, :SummaryBuilder, :SUMMARY_LIMIT
      private_constant :OBJECT_KEYWORDS, :CLAUSE_KEYWORDS
    end
  end
end
