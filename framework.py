"""
Lórien - Lightweight Python Web Framework
A minimal web framework built on Python's http.server module.
"""

from http.server import HTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs, unquote, quote
import json
import os
import mimetypes
from jinja2 import Environment, FileSystemLoader


def parse_form_body(body):
    """Parse URL-encoded form data."""
    if not body:
        return {}
    result = {}
    for pair in body.split('&'):
        if '=' in pair:
            key, value = pair.split('=', 1)
            key = unquote(key.replace('+', ' '))
            value = unquote(value.replace('+', ' '))
            if key in result:
                if isinstance(result[key], list):
                    result[key].append(value)
                else:
                    result[key] = [result[key], value]
            else:
                result[key] = value
    return result


class Request:
    """Represents an HTTP request."""

    def __init__(self, method, path, query_string, headers, body, cookies):
        self.method = method
        self.path = path
        self.query = parse_qs(query_string)
        self.headers = headers
        self.body = body
        self.cookies = cookies
        self.user = None
        self.session_id = None
        self.form = {}
        self.json_data = None
        self.path_params = {}

        content_type = headers.get('Content-Type', '')
        if 'application/x-www-form-urlencoded' in content_type:
            self.form = parse_form_body(body)
        elif 'application/json' in content_type:
            try:
                self.json_data = json.loads(body)
            except (json.JSONDecodeError, ValueError):
                pass

    def get_query(self, key, default=None):
        """Get a query parameter value."""
        values = self.query.get(key, [])
        return values[0] if values else default


class Response:
    """Represents an HTTP response."""

    def __init__(self, body='', status=200, content_type='text/html; charset=utf-8', headers=None):
        self.body = body
        self.status = status
        self.content_type = content_type
        self.headers = headers or {}
        self.cookies = []

    def set_cookie(self, name, value, max_age=86400 * 30, path='/'):
        self.cookies.append(
            f'{name}={quote(str(value))}; Path={path}; Max-Age={max_age}; HttpOnly; SameSite=Lax'
        )

    def delete_cookie(self, name, path='/'):
        self.cookies.append(f'{name}=; Path={path}; Max-Age=0; HttpOnly')


def redirect(url, status=302):
    """Create a redirect response."""
    resp = Response(status=status)
    resp.headers['Location'] = url
    return resp


def json_response(data, status=200):
    """Create a JSON response."""
    return Response(
        json.dumps(data, default=str),
        status=status,
        content_type='application/json'
    )


def flash(request, response, message, category='info'):
    """Set a flash message via cookie."""
    encoded = quote(json.dumps({'message': message, 'category': category}))
    response.set_cookie('_flash', encoded, max_age=60)


def get_flash(request):
    """Get and clear flash message."""
    raw = request.cookies.get('_flash')
    if raw:
        try:
            return json.loads(unquote(raw))
        except (json.JSONDecodeError, ValueError):
            pass
    return None


class App:
    """The main application class."""

    def __init__(self, template_dir='templates', static_dir='static'):
        self.routes = []
        self.middleware = []
        base_dir = os.path.dirname(os.path.abspath(__file__))
        self.template_dir = os.path.join(base_dir, template_dir)
        self.static_dir = os.path.join(base_dir, static_dir)
        self.jinja_env = Environment(
            loader=FileSystemLoader(self.template_dir),
            autoescape=True
        )
        self.jinja_env.globals['get_flash'] = get_flash
        self.context_processors = []

    def route(self, path, methods=None):
        """Decorator to register a route."""
        if methods is None:
            methods = ['GET']

        def decorator(func):
            pattern_parts = path.strip('/').split('/')
            self.routes.append({
                'pattern': path,
                'parts': pattern_parts,
                'methods': [m.upper() for m in methods],
                'handler': func,
            })
            return func

        return decorator

    def add_middleware(self, func):
        """Register middleware that runs before route handlers."""
        self.middleware.append(func)

    def add_context_processor(self, func):
        """Register a function that adds variables to all template contexts."""
        self.context_processors.append(func)

    def render(self, request, template_name, **context):
        """Render a Jinja2 template."""
        context['request'] = request
        context['user'] = request.user
        flash_msg = get_flash(request)
        if flash_msg:
            context['flash'] = flash_msg
        for processor in self.context_processors:
            context.update(processor(request))
        template = self.jinja_env.get_template(template_name)
        resp = Response(template.render(**context))
        if flash_msg:
            resp.delete_cookie('_flash')
        return resp

    def _match_route(self, method, path):
        """Find a matching route for the given method and path."""
        path = path.rstrip('/')
        if path == '':
            path = '/'

        for route in self.routes:
            if method not in route['methods']:
                continue

            route_path = route['pattern'].rstrip('/')
            if route_path == '':
                route_path = '/'

            if route_path == path:
                return route['handler'], {}

            route_parts = route_path.strip('/').split('/')
            path_parts = path.strip('/').split('/')

            if len(route_parts) != len(path_parts):
                continue

            params = {}
            match = True
            for rp, pp in zip(route_parts, path_parts):
                if rp.startswith('<') and rp.endswith('>'):
                    param_name = rp[1:-1]
                    params[param_name] = unquote(pp)
                elif rp != pp:
                    match = False
                    break

            if match:
                return route['handler'], params

        return None, {}

    def handle_request(self, request):
        """Process a request through middleware and route handlers."""
        if request.path.startswith('/static/'):
            return self._serve_static(request.path)

        for mw in self.middleware:
            result = mw(request)
            if result is not None:
                return result

        handler, params = self._match_route(request.method, request.path)
        if handler is None:
            return self.render(request, 'error.html', error_code=404, error_message='Page not found')

        try:
            return handler(request, **params)
        except Exception as e:
            import traceback
            traceback.print_exc()
            return Response(
                f'<h1>500 Internal Server Error</h1><pre>{str(e)}</pre>',
                status=500
            )

    def _serve_static(self, path):
        """Serve a static file."""
        relative_path = path[len('/static/'):]
        file_path = os.path.join(self.static_dir, relative_path)
        file_path = os.path.normpath(file_path)

        if not file_path.startswith(self.static_dir):
            return Response('Forbidden', status=403)

        if not os.path.isfile(file_path):
            return Response('Not Found', status=404)

        content_type, _ = mimetypes.guess_type(file_path)
        with open(file_path, 'rb') as f:
            content = f.read()

        return Response(content, content_type=content_type or 'application/octet-stream')

    def run(self, host='0.0.0.0', port=8000):
        """Start the HTTP server."""
        app_ref = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                self._handle('GET')

            def do_POST(self):
                self._handle('POST')

            def do_PUT(self):
                self._handle('PUT')

            def do_DELETE(self):
                self._handle('DELETE')

            def _handle(self, method):
                parsed = urlparse(self.path)
                path = unquote(parsed.path)

                content_length = int(self.headers.get('Content-Length', 0))
                body = self.rfile.read(content_length).decode('utf-8') if content_length > 0 else ''

                cookies = {}
                cookie_header = self.headers.get('Cookie', '')
                if cookie_header:
                    for cookie in cookie_header.split(';'):
                        cookie = cookie.strip()
                        if '=' in cookie:
                            name, value = cookie.split('=', 1)
                            cookies[name.strip()] = unquote(value.strip())

                request = Request(method, path, parsed.query, dict(self.headers), body, cookies)
                response = app_ref.handle_request(request)

                self.send_response(response.status)
                self.send_header('Content-Type', response.content_type)
                for key, value in response.headers.items():
                    self.send_header(key, value)
                for cookie in response.cookies:
                    self.send_header('Set-Cookie', cookie)
                self.end_headers()

                if isinstance(response.body, bytes):
                    self.wfile.write(response.body)
                elif response.body:
                    self.wfile.write(response.body.encode('utf-8'))

            def log_message(self, format, *args):
                print(f"  {args[0]}")

        print(f"""
  ╔══════════════════════════════════════════╗
  ║                                          ║
  ║   🌿 Lórien — Home Guardian              ║
  ║                                          ║
  ║   Running at http://{host}:{port}        ║
  ║                                          ║
  ╚══════════════════════════════════════════╝
        """)
        server = HTTPServer((host, port), Handler)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            print("\n  Lórien is resting. Farewell.")
            server.server_close()
