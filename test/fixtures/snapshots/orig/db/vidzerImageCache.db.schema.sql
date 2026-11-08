CREATE TABLE cacheObject (
        _id integer primary key,
        url text,
        key text,
        relativePath text,
        eTag text,
        validTill integer,
        touched integer,
        length integer
        );
