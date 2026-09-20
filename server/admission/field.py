"""Private block-server field endpoints. Route lease and world pin every request."""
from .service import AdmissionError
from server.domain.rules import DomainError


def field_request(service, data, secret, action):
    service.require_server(secret)
    with service.lock:
        route = service.route
        if not route or route['generation'] != data.get('generation'):
            raise AdmissionError(409, 'generation_mismatch')
        if route['lease_until'] <= service.clock():
            raise AdmissionError(409, 'lease_expired')
        if route['world'] != data.get('world'):
            raise AdmissionError(409, 'world_mismatch')
        block = service.config['block_id']
        journal = service.journal
        try:
            if action == 'load':
                return journal.read(block)
            if action not in ('acquire', 'save', 'release', 'fallback'):
                raise AdmissionError(404, 'not_found')
            command = {'type': 'field_' + action}
            if action != 'fallback':
                command.update(generation=data['generation'], writer=data.get('writer'))
            if action == 'acquire':
                command.update(world=data['world'], layout=data.get('layout'))
            if action in ('save', 'release'):
                command.update(revision=data.get('revision'), snapshot=data.get('snapshot'))
            with journal.lock:
                if action == 'acquire' and 'field' not in journal.read(block)['state']:
                    current = journal.catch_up(block)
                    if current['state']['cursor'] + 60 <= int(journal.clock()):
                        raise AdmissionError(503, 'catchup_pending')
                result = journal.field_command(block, data.get('command_id'), command)
                current = journal.read(block)
                field = current['state'].get('field')
                remaining = max(0, field['lease_until'] - journal.clock()) if field else 0
                return {**current, 'receipt': result, 'lease_remaining_seconds': remaining}
        except DomainError as exc:
            raise AdmissionError(409, str(exc)) from exc
