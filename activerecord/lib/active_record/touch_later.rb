# frozen_string_literal: true

module ActiveRecord
  # Active Record Touch Later
  # =========================
  module TouchLater # :nodoc:
    def before_committed!
      touch_deferred_attributes if has_defer_touch_attrs? && persisted?
      super
    end

    def committed!(should_run_callbacks: true) # :nodoc:
      @_touch_later_snapshots = nil
      super
    end

    def rolledback!(force_restore_state: false, should_run_callbacks: true) # :nodoc:
      super
    ensure
      restore_touch_later_state(force_restore_state)
    end

    def touch_later(*names) # :nodoc:
      _raise_record_not_touched_error unless persisted?

      prev_defer_touch_attrs = @_defer_touch_attrs&.dup
      prev_touch_time = @_touch_time

      @_defer_touch_attrs ||= timestamp_attributes_for_update_in_model
      @_defer_touch_attrs |= names.map! do |name|
        resolve_alias(name.to_s)
      end unless names.empty?

      remember_touch_later_state(prev_defer_touch_attrs, prev_touch_time)

      @_touch_time = current_time_from_proper_timezone

      surreptitiously_touch @_defer_touch_attrs
      add_to_transaction
      @_new_record_before_last_commit ||= false

      # touch the parents as we are not calling the after_save callbacks
      self.class.reflect_on_all_associations.each do |r|
        if touch = r.options[:touch]
          if r.macro == :belongs_to
            ActiveRecord::Associations::Builder::BelongsTo.touch_record(self, :attribute_change_to_be_saved, r.name, touch)
          elsif r.macro == :has_one
            ActiveRecord::Associations::Builder::HasOne.touch_record(self, r.name, touch)
          end
        end
      end
    end

    def touch(*names, time: nil) # :nodoc:
      if has_defer_touch_attrs?
        names |= @_defer_touch_attrs
        super(*names, time: time)
        @_defer_touch_attrs, @_touch_time, @_touch_later_snapshots = nil, nil, nil
      else
        super
      end
    end

    private
      def init_internals
        super
        @_defer_touch_attrs = nil
        @_touch_later_snapshots = nil
      end

      def remember_touch_later_state(prev_defer_touch_attrs, prev_touch_time)
        transaction = self.class.with_connection(&:current_transaction)
        return unless transaction.open?

        @_touch_later_snapshots ||= []
        snapshot = @_touch_later_snapshots.last
        if snapshot.nil? || snapshot[:transaction] != transaction
          snapshot = {
            transaction: transaction,
            defer_touch_attrs: prev_defer_touch_attrs,
            touch_time: prev_touch_time,
            attrs: {}
          }
          @_touch_later_snapshots << snapshot
        end

        @_defer_touch_attrs.each do |attr_name|
          unless snapshot[:attrs].key?(attr_name)
            snapshot[:attrs][attr_name] = @attributes[attr_name].value
          end
        end
      end

      def restore_touch_later_state(force_restore_state)
        return unless @_touch_later_snapshots

        while (snapshot = @_touch_later_snapshots.last) &&
              (force_restore_state || snapshot[:transaction].state.finalized?)
          @_touch_later_snapshots.pop
          unless frozen?
            snapshot[:attrs].each do |attr_name, value|
              @attributes.write_from_database(attr_name, value)
            end
          end
          @_defer_touch_attrs = snapshot[:defer_touch_attrs]
          @_touch_time = snapshot[:touch_time]
        end

        @_touch_later_snapshots = nil if @_touch_later_snapshots.empty?
      end

      def surreptitiously_touch(attr_names)
        attr_names.each do |attr_name|
          _write_attribute(attr_name, @_touch_time)
          clear_attribute_change(attr_name)
        end
      end

      def touch_deferred_attributes
        @_skip_dirty_tracking = true
        touch(time: @_touch_time)
      end

      def has_defer_touch_attrs?
        @_defer_touch_attrs.present?
      end
  end
end
