// A PAST EVENT JUST ADDED (owner, Sep 27 2026).
//
// "Add past event" makes the event at once – no form – dated YESTERDAY (a day
// that has passed everywhere, so it is over and opens on its Memories page)
// and named after the record page. Until the host changes them, Make it
// yours' chips ASK rather than state: the day reads "Yesterday – was it?" and
// the name is an empty "Name it".

/// The record page's own name – what a past event is called until named.
const kRecordTitle = 'Looking Back';

/// [facts] (the setup facts, in the server's shape) as a just-added past
/// event's first open shows them. [dayGuess] is the ISO day it was started on.
List<Map<String, dynamic>> askPastEventFacts(List<Map<String, dynamic>> facts, String dayGuess) => [
      for (final f in facts)
        if (f['key'] == 'when' && f['value'] == dayGuess)
          {...f, 'label': 'Yesterday – was it?'}
        else if (f['key'] == 'name' && f['value'] == kRecordTitle)
          {...f, 'value': null, 'label': null}
        else
          f,
    ];
