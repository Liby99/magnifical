import Foundation

extension ProviderClient {
    func calendars(accountID: String) async throws -> [ProviderCalendar] {
        let google = provider == .google
        var calendars: [String: ProviderCalendar] = [:]
        _ = try await pages(google ? ["users", "me", "calendarList"] : ["calendars"],
                            query: google ? ["maxResults": "250"] : [:]) { item in
            if item["deleted"] as? Bool == true {
                return
            }
            let source = try calendar(item, accountID: accountID)
            calendars[source.id] = source
        }
        return calendars.values.sorted {
            if $0.isDefault != $1.isDefault {
                return $0.isDefault
            }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private func calendar(_ item: Object, accountID: String) throws -> ProviderCalendar {
        let google = provider == .google
        guard let id = item["id"] as? String, !id.isEmpty,
              let title = item[google ? "summary" : "name"] as? String else {
            throw ProviderFailure.incomplete
        }
        let writable = google ? ["owner", "writer"].contains(item["accessRole"] as? String ?? "") :
            item["canEdit"] as? Bool == true
        let name = (item["summaryOverride"] as? String ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.isEmpty || name.caseInsensitiveCompare(id) == .orderedSame ? provider.title : name
        return ProviderCalendar(accountID: accountID, sourceID: id, title: label,
                                canEdit: writable,
                                isDefault: item[google ? "primary" : "isDefaultCalendar"] as? Bool == true)
    }

    func fetch(_ calendar: ProviderCalendar, in range: Range<Date>,
               previous: ProviderWindow? = nil) async throws -> ProviderWindow {
        let compatible = previous?.calendar.id == calendar.id && previous?.range == range &&
            previous?.calendar.isDefault == calendar.isDefault
        if compatible, let previous, previous.cursor != nil {
            do {
                return try await load(calendar, range, since: previous)
            } catch ProviderFailure.gone {
                // Google 410 and Graph invalidated cursors require a complete replacement.
                // The caller still has the old window until this fetch succeeds.
            }
        }
        return try await load(calendar, range, since: nil)
    }

    private func load(_ calendar: ProviderCalendar, _ range: Range<Date>,
                      since previous: ProviderWindow?) async throws -> ProviderWindow {
        let parts: [String]
        let query: [String: String]
        let from = range.lowerBound.ISO8601Format()
        let to = range.upperBound.ISO8601Format()
        switch provider {
        case .google:
            parts = ["calendars", calendar.sourceID, "events"]
            query = [
                "timeMin": from,
                "timeMax": to,
                "singleEvents": "true",
                "showDeleted": "true",
                "maxResults": "2500",
            ]
        case .microsoft:
            // Graph v1.0 supports calendarView/delta for the default calendar. Other
            // calendars use an expanded, paged view and full-window reconciliation.
            parts = calendar.isDefault ? ["calendarView", "delta"] : ["calendars", calendar.sourceID, "calendarView"]
            query = ["startDateTime": from, "endDateTime": to]
        }
        var events = previous?.events ?? [:]
        // A provider can replace an ordinary occurrence with an exception that
        // has a different write ID but the same original scheduled slot.
        var sourceBySlot = Dictionary(
            events.values.map { ($0.row.id, $0.sourceID) },
            uniquingKeysWith: { _, new in new }
        )
        let cursor = try await pages(parts, query: query, cursor: previous?.cursor) { item in
            guard let id = item["id"] as? String, !id.isEmpty else { throw ProviderFailure.incomplete }
            if let marker = item["@removed"], !(marker is Object) {
                throw ProviderFailure.incomplete
            }
            if let old = events.removeValue(forKey: id) {
                sourceBySlot[old.row.id] = nil
            }
            if item["status"] as? String == "cancelled" || item["isCancelled"] as? Bool == true ||
                item["@removed"] != nil {
                return
            }
            let event = try occurrence(item, calendar: calendar, sourceID: id)
            if let old = previous?.events[id], let version = old.version,
               version == event.version, old.row != event.row {
                // A delta with unchanged revision but missing or contradictory
                // display fields must not erase the saved title or location.
                throw ProviderFailure.incomplete
            }
            if let oldID = sourceBySlot.removeValue(forKey: event.row.id) {
                events[oldID] = nil
            }
            // A move can leave the originally requested range. Deltas may also
            // include unrelated events from outside a bounded initial sync.
            let inRange = event.row.start < range.upperBound && event.row.end > range.lowerBound
            if inRange {
                events[id] = event
                sourceBySlot[event.row.id] = id
            }
        }
        if cursor == nil && (provider == .google || calendar.isDefault) {
            throw ProviderFailure.incomplete
        }
        return ProviderWindow(calendar: calendar, range: range, events: events, cursor: cursor)
    }

    private func occurrence(_ item: Object, calendar: ProviderCalendar, sourceID: String) throws -> ProviderOccurrence {
        guard let start = item["start"] as? Object, let end = item["end"] as? Object else {
            throw ProviderFailure.incomplete
        }
        let google = provider == .google
        let allDay = google ? start["date"] != nil : item["isAllDay"] as? Bool == true
        if google {
            guard allDay == (end["date"] != nil), allDay != (start["dateTime"] != nil),
                  allDay != (end["dateTime"] != nil) else { throw ProviderFailure.incomplete }
        }
        let firstZone = zoneID(item, field: "start")
        let lastZone = zoneID(item, field: "end")
        if !google {
            guard item["isAllDay"] == nil || item["isAllDay"] is Bool else { throw ProviderFailure.incomplete }
            if allDay, firstZone != lastZone {
                throw ProviderFailure.incomplete
            }
        }
        let lower = try eventDate(start, allDay: allDay, original: firstZone)
        let upper = try eventDate(end, allDay: allDay, original: lastZone)
        guard upper > lower || (!allDay && upper == lower) else { throw ProviderFailure.incomplete }
        let name = item[google ? "summary" : "subject"]
        let place = item["location"]
        guard name == nil || name is NSNull || name is String,
              place == nil || place is NSNull || (google ? place is String : place is Object) else {
            throw ProviderFailure.incomplete
        }
        let title = name as? String ?? ""
        let label = google ? place : (place as? Object)?["displayName"]
        guard label == nil || label is NSNull || label is String else { throw ProviderFailure.incomplete }
        let location = label as? String
        let version = item[google ? "etag" : "@odata.etag"] as? String
        let id = try occurrenceID(item, calendarID: calendar.id, sourceID: sourceID)
        let hasGuests = (item["attendees"] != nil && (item["attendees"] as? [Object])?.isEmpty != true) ||
            item["attendeesOmitted"] as? Bool == true
        let guest: Bool
        let special: Bool
        let recurring: Bool
        if google {
            guest = (item["organizer"] as? Object)?["self"] as? Bool != true
            special = (item["eventType"] as? String ?? "default") != "default" || item["locked"] as? Bool == true ||
                item["recurrence"] != nil
            recurring = item["recurringEventId"] != nil
        } else {
            guest = item["isOrganizer"] as? Bool != true
            let type = item["type"] as? String
            special = !["singleInstance", "occurrence", "exception"].contains(type ?? "")
            recurring = type == "occurrence" || type == "exception"
        }
        let restriction: ProviderFailure? = if guest || hasGuests {
            .meeting
        } else if special || lower == upper {
            .specialEvent
        } else {
            nil
        }
        let row = ExternalCalendarSnapshot.Event(id: id, title: title.isEmpty ? "Busy" : title, start: lower,
                                                 end: upper == lower ? lower.addingTimeInterval(60) : upper,
                                                 allDay: allDay, location: location, color: google ? "blue" : "purple")
        return ProviderOccurrence(
            sourceID: sourceID,
            version: version,
            recurring: recurring,
            canEditLocation: google || hasPlainLocation(item),
            restriction: restriction,
            row: row
        )
    }

    /// Graph replaces the entire locations collection when the singular location
    /// is patched. Keep a plain text edit from dropping room or address metadata.
    private func hasPlainLocation(_ event: Object) -> Bool {
        let location = event["location"] as? Object ?? [:]
        let name = location["displayName"] as? String ?? ""
        func plain(_ item: Object) -> Bool {
            for (key, value) in item {
                if value is NSNull || (value as? String)?.isEmpty == true || (value as? Object)?.isEmpty == true {
                    continue
                }
                switch key {
                case "displayName", "uniqueId": guard value as? String == name else { return false }
                case "locationType": guard value as? String == "default" else { return false }
                case "uniqueIdType": guard ["unknown", "private"].contains(value as? String) else { return false }
                default: return false
                }
            }
            return true
        }
        guard plain(location) else { return false }
        if let locations = event["locations"], !(locations is NSNull) {
            guard let list = locations as? [Object], list.count <= 1, list.allSatisfy(plain) else { return false }
        }
        return true
    }

    private func occurrenceID(_ item: Object, calendarID: String, sourceID: String) throws -> String {
        let google = provider == .google
        if let master = item[google ? "recurringEventId" : "seriesMasterId"] as? String, !master.isEmpty {
            if google, let original = item["originalStartTime"] as? Object {
                let day = original["date"] != nil
                let slot = try eventDate(original, allDay: day)
                return ExternalCalendarSnapshot.opaqueID(calendarID, master, day ? "day" : "time", slot.ISO8601Format())
            }
            if !google, let original = item["originalStart"] as? String {
                let slot = try ProviderDates.instant(original)
                return ExternalCalendarSnapshot.opaqueID(calendarID, master, "time", slot.ISO8601Format())
            }
        }
        return ExternalCalendarSnapshot.opaqueID(calendarID, sourceID)
    }

    /// Check current rights even for inserts. For mutations also reread the exact
    /// occurrence, then precondition the write on the version shown to the user.
    @discardableResult
    func save(_ draft: ProviderEventDraft, in calendar: ProviderCalendar, deleting: Bool = false,
              authorizeWrite: @Sendable () async throws -> Void = {}) async throws -> ProviderWriteReceipt {
        guard calendar.canEdit else { throw ProviderFailure.readOnly }
        guard deleting ? draft.original != nil : draft.validationMessage == nil
        else { throw ProviderFailure.invalidEvent }
        let google = provider == .google
        let base = ["calendars", calendar.sourceID]
        let rights = google ? ["users", "me", "calendarList", calendar.sourceID] : base
        let version = try draft.original?.requireMutable(in: calendar)
        let updated = try await self.calendar(request(url(rights)), accountID: calendar.accountID)
        guard updated.id == calendar.id, updated.canEdit else { throw ProviderFailure.readOnly }
        var path = base + ["events"]
        var current: Object = [:]
        if let original = draft.original {
            path.append(original.sourceID)
            current = try await request(url(path))
            guard current["id"] as? String == original.sourceID,
                  current[google ? "etag" : "@odata.etag"] as? String == version,
                  current["@removed"] == nil, current["status"] as? String != "cancelled",
                  current["isCancelled"] as? Bool != true else {
                throw ProviderFailure.conflict
            }
            let remote = try occurrence(current, calendar: calendar, sourceID: original.sourceID)
            _ = try remote.requireMutable(in: updated)
            guard remote.row == original.row, remote.recurring == original.recurring else {
                throw ProviderFailure.conflict
            }
            if !deleting, draft.location != (original.row.location ?? ""),
               !original.canEditLocation || !remote.canEditLocation {
                throw ProviderFailure.structuredLocation
            }
        }
        try await authorizeWrite()
        if deleting, let original = draft.original {
            _ = try await request(url(path), method: "DELETE", version: version)
            return ProviderWriteReceipt(sourceID: original.sourceID, version: nil, draft: draft, deleting: true)
        }
        let body = try fields(for: draft, current: current)
        if body.isEmpty, let original = draft.original {
            return ProviderWriteReceipt(sourceID: original.sourceID, version: version, draft: draft, deleting: false)
        }
        let method = draft.original == nil ? "POST" : "PATCH"
        let response = try await request(url(path), method: method, body: body, version: version)
        guard let id = response["id"] as? String, !id.isEmpty, response["@removed"] == nil,
              response["status"] as? String != "cancelled", response["isCancelled"] as? Bool != true else {
            throw ProviderFailure.uncertain
        }
        if let expected = body["id"] as? String, expected != id {
            throw ProviderFailure.uncertain
        }
        if let original = draft.original, id != original.sourceID {
            // Graph can replace a recurring slot with an exception having a new ID.
            guard original.recurring,
                  (try? occurrenceID(response, calendarID: calendar.id, sourceID: id)) == original.row.id else {
                throw ProviderFailure.uncertain
            }
        }
        return ProviderWriteReceipt(sourceID: id, version: response[google ? "etag" : "@odata.etag"] as? String,
                                    draft: draft, deleting: false)
    }

    private func fields(for draft: ProviderEventDraft, current: Object) throws -> Object {
        let google = provider == .google
        let original = draft.original?.row
        var fields = try dateFields(for: draft, current: current)
        if original == nil {
            // Idempotency keys are generated when the draft opens, not per attempt.
            if google {
                fields["id"] = draft.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            } else {
                fields["transactionId"] = draft.id.uuidString
            }
        }
        if original?.title != draft.title {
            fields[google ? "summary" : "subject"] = draft.title
        }
        if (original?.location ?? "") != draft.location {
            if google {
                fields["location"] = draft.location
            } else {
                fields["location"] = ["displayName": draft.location]
            }
        }
        return fields
    }
}
